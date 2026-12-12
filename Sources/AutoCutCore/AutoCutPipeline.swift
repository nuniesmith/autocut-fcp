import Foundation

/// The finished edit.
public struct AutoCutResult {
    /// The new FCPXML, ready to send to Final Cut Pro.
    public var fcpxml: Data
    public var report: EditReport
    /// Cut plans keyed by asset ID.
    public var plans: [String: CutPlan]
    /// Files that couldn't be analysed, with the reason. Their clips are left as they were.
    public var problems: [String]

    /// A short, human-readable summary.
    public var summary: String {
        let fillers = plans.values.reduce(0) { $0 + $1.fillerCount }
        let pauses = plans.values.reduce(0) { $0 + $1.pauseCount }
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
        lines.append(contentsOf: problems.map { "⚠️ \($0)" })
        return lines.joined(separator: "\n")
    }

    static func clock(_ s: Double) -> String {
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
    /// Decodes a media file to 16 kHz mono. Replaceable for testing.
    public var audioLoader: (URL) async throws -> [Float]
    public let sampleRate: Double = 16_000

    public init(settings: AutoCutSettings = AutoCutSettings(), transcriber: SpeechTranscriber? = nil) {
        self.settings = settings
        self.transcriber = transcriber
        #if canImport(AVFoundation)
        self.audioLoader = { try await AudioLoader.loadMono(url: $0) }
        #else
        self.audioLoader = { _ in throw AudioLoaderError.unsupportedPlatform }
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
                progress("\(label): reading audio…")
                let samples = try await audioLoader(url)
                guard !samples.isEmpty else { problems.append("\(ref.name): no audio."); continue }
                let duration = Double(samples.count) / sampleRate

                progress("\(label): finding pauses…")
                let silences = SilenceDetector.detect(samples: samples, sampleRate: sampleRate,
                                                      thresholdDB: settings.silenceThresholdDB,
                                                      minDuration: min(0.3, settings.minPause))

                var words: [Word] = []
                if settings.cutFillers, let transcriber {
                    progress("\(label): listening for ums and uhs (first run downloads the model)…")
                    words = try await transcriber.words(for: samples)
                }

                plans[ref.assetID] = CutPlanner.plan(duration: duration, silences: silences,
                                                     words: words, settings: settings)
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
}
