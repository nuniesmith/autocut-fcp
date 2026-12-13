import Foundation

/// The finished edit.
public struct AutoCutResult {
    /// The new FCPXML, ready to send to Final Cut Pro.
    public var fcpxml: Data
    public var report: EditReport
    /// Cut plans keyed by asset ID.
    public var plans: [String: CutPlan]
    /// Analysis failures, including partial results when transcription was unavailable.
    public var problems: [String]

    /// A short, human-readable summary.
    public var summary: String {
        let fillers = report.fillersRemoved
        let pauses = report.pausesRemoved
        var lines = [
            "Removed \(pauses) pause\(pauses == 1 ? "" : "s") and \(fillers) filler word\(fillers == 1 ? "" : "s").",
            String(format: "Length: %@ → %@", Self.clock(report.originalSeconds), Self.clock(report.newSeconds)),
        ]
        if !report.projectNames.isEmpty {
            lines.append("New project: \(report.projectNames.joined(separator: ", "))")
        }
        if !report.skippedClips.isEmpty {
            lines.append("Left alone (multicam, compound and speed-changed clips aren't supported yet): \(report.skippedClips.count)")
        }
        if report.droppedAttachments > 0 {
            lines.append("Removed \(report.droppedAttachments) marker(s)/connected item(s) from cut clips — run AutoCut before adding titles or B-roll.")
        }
        if report.droppedTransitions > 0 {
            lines.append("Removed \(report.droppedTransitions) transition(s) next to cut clips.")
        }
        lines.append(contentsOf: (report.warnings + problems).map { "⚠️ \($0)" })
        return lines.joined(separator: "\n")
    }

    static func clock(_ s: Double) -> String {
        if s > 0 && s < 1 { return "<1s" }
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }
}

public enum AutoCutError: LocalizedError {
    case nothingAnalysed([String])
    public var errorDescription: String? {
        switch self {
        case .nothingAnalysed(let problems):
            return "Couldn't analyse any clips.\n" + problems.joined(separator: "\n")
        }
    }
}

/// Runs the whole job: read FCPXML → analyse each media file → write new FCPXML.
public final class AutoCutPipeline {
    public var settings: AutoCutSettings
    /// Used when `settings.cutFillers` is on. Nil = pauses only.
    public var transcriber: SpeechTranscriber?
    /// Decodes the requested file interval to 16 kHz mono.
    public var audioLoader: (URL, TimeRange) async throws -> [Float]
    public let sampleRate: Double = 16_000

    public init(settings: AutoCutSettings = AutoCutSettings(), transcriber: SpeechTranscriber? = nil) {
        self.settings = settings
        self.transcriber = transcriber
        #if canImport(AVFoundation)
        self.audioLoader = AudioLoader.loadMono
        #else
        self.audioLoader = { _, _ in throw AudioLoaderError.unsupportedPlatform }
        #endif
    }

    #if canImport(WhisperKit)
    /// Convenience: a pipeline using on-device Whisper with the model from `settings`.
    public static func withWhisper(settings: AutoCutSettings) -> AutoCutPipeline {
        AutoCutPipeline(settings: settings,
                        transcriber: WhisperTranscriber(model: settings.model, language: settings.language))
    }
    #endif

    /// - Parameter progress: called with a status message; may be called off the main thread.
    public func run(fcpxml data: Data, progress: @escaping (String) -> Void = { _ in }) async throws -> AutoCutResult {
        let project = try FCPXMLProject(data: data)
        let media = project.mediaToAnalyze()

        var plans: [String: CutPlan] = [:]
        var problems: [String] = []

        for (index, ref) in media.enumerated() {
            let label = "[\(index + 1)/\(media.count)] \(ref.name)"
            guard ref.hasAudio else { continue }
            guard let url = ref.url else {
                problems.append("\(ref.name): media file location not found in the XML.")
                continue
            }
            do {
                var cuts: [PlannedCut] = []
                var end = 0.0
                var speech = settings.cutFillers ? transcriber : nil
                for range in ref.ranges {
                    let plan = try await analyze(url, range: range, speech: &speech, problems: &problems,
                                                 label: label, progress: progress)
                    guard let duration = plan.duration, duration > 0 else { continue }
                    end = range.start + duration
                    for cut in plan.cuts {
                        let fileRange = TimeRange(range.start + cut.range.start, range.start + cut.range.end)
                        cuts.append(PlannedCut(range: fileRange, reason: cut.reason))
                    }
                }
                guard end > 0 else { problems.append("\(ref.name): no audio."); continue }
                let keep = CutPlanner.complement(of: cuts.map(\.range), within: end)
                plans[ref.assetID] = CutPlan(keep: keep, cuts: cuts, duration: end)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problems.append("\(ref.name): \(error.localizedDescription)")
            }
        }

        if plans.isEmpty {
            throw AutoCutError.nothingAnalysed(problems.isEmpty
                ? ["No plain video or audio clips found in the project's main storyline."]
                : problems)
        }

        progress("Building the new timeline…")
        let report = project.applyCuts(plans)
        return AutoCutResult(fcpxml: project.xmlData(), report: report, plans: plans, problems: problems)
    }

    /// Keep only frame levels between reads so pauses can span chunk boundaries.
    private func analyze(_ url: URL, range: TimeRange, speech: inout SpeechTranscriber?,
                         problems: inout [String], label: String, progress: (String) -> Void) async throws -> CutPlan {
        var levels: [Double] = []
        var words: [Word] = []
        let frameSeconds = 0.02
        var cursor = 0.0
        while cursor < range.duration {
            try Task.checkCancellation()
            let end = min(cursor + 60, range.duration)
            // Give Whisper context on both sides, but assign each word to just one minute.
            let context = speech == nil ? 0.0 : 1.0
            let start = max(0, cursor - context)
            let read = TimeRange(range.start + start, range.start + min(range.duration, end + context))
            progress("\(label): finding pauses at \(AutoCutResult.clock(read.start))…")
            let samples = try await audioLoader(url, read)
            let first = Int(((cursor - start) * sampleRate).rounded())
            let last = min(samples.count, Int(((end - start) * sampleRate).rounded()))
            guard last > first else { break }
            levels += SilenceDetector.frameLevelsDB(samples[first..<last], frameLength: Int(sampleRate * frameSeconds))
            if let recognizer = speech {
                progress("\(label): listening for ums and uhs (first run downloads the model)…")
                do {
                    for word in try await recognizer.words(for: samples) {
                        let middle = start + (word.start + word.end) / 2
                        if cursor <= middle && middle < end {
                            words.append(Word(word.text, start + word.start, start + word.end))
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    problems.append("\(label): transcription failed; using pauses only for the rest of this recording. \(error.localizedDescription)")
                    speech = nil
                }
            }
            // Resampling can return a partial final frame on every read. That
            // frame already has a level; keep the next read on the time grid.
            let decoded = Double(last - first) / sampleRate
            if end == range.duration || end - cursor - decoded >= frameSeconds {
                cursor = min(end, cursor + decoded)
                break
            }
            cursor = end
        }
        let silences = SilenceDetector.detect(levels: levels, frameSeconds: frameSeconds, total: cursor,
                                              thresholdDB: settings.silenceThresholdDB, minDuration: settings.minPause)
        return CutPlanner.plan(duration: cursor, silences: silences, words: words, settings: settings)
    }
}
