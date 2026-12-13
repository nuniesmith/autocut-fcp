import Foundation
#if canImport(FoundationXML)
import FoundationXML   // Linux keeps XMLDocument in a separate module
#endif

/// A media file used by the project's timeline that needs to be analysed.
public struct MediaReference: Sendable, Hashable {
    public var assetID: String
    public var name: String
    public var url: URL?
    /// The asset's own start time (often its timecode, e.g. 3600s = 01:00:00:00).
    public var assetStart: Rational
    public var hasAudio: Bool
    /// Selected portions in seconds from the beginning of the file.
    public var ranges: [TimeRange]
}

/// What the rewrite did, for the summary shown to the user.
public struct EditReport: Sendable {
    public var projectNames: [String] = []
    public var clipsCut = 0
    public var piecesCreated = 0
    public var pausesRemoved = 0
    public var fillersRemoved = 0
    public var originalSeconds = 0.0
    public var newSeconds = 0.0
    /// Spine items we don't know how to cut yet (multicam, compound and retimed clips).
    public var skippedClips: [String] = []
    /// Markers, titles and connected clips removed from cut clips.
    public var droppedAttachments = 0
    public var droppedTransitions = 0
    public var warnings: [String] = []
}

public enum FCPXMLError: LocalizedError {
    case notFCPXML
    case noProject

    public var errorDescription: String? {
        switch self {
        case .notFCPXML: return "That doesn't look like Final Cut Pro XML."
        case .noProject: return "No project found. Drag a project (not a clip or event) onto AutoCut."
        }
    }
}

/// Reads a Final Cut Pro XML document, and rewrites its project timelines so the
/// unwanted parts of each clip are removed.
public final class FCPXMLProject {
    public let document: XMLDocument
    private var assets: [String: XMLElement] = [:]
    private var formats: [String: XMLElement] = [:]

    public init(data: Data) throws {
        do {
            document = try XMLDocument(data: data, options: [])
        } catch {
            throw FCPXMLError.notFCPXML
        }
        guard let root = document.rootElement(), root.name == "fcpxml" else { throw FCPXMLError.notFCPXML }
        for resources in root.elements(forName: "resources") {
            for el in resources.elements(forName: "asset") { if let id = el.attr("id") { assets[id] = el } }
            for el in resources.elements(forName: "format") { if let id = el.attr("id") { formats[id] = el } }
        }
        guard !projectSequences().isEmpty else { throw FCPXMLError.noProject }
    }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    /// Every distinct media file whose audio decides the cuts: the file behind each
    /// plain clip, and for synchronized clips the separate mic recording.
    public func mediaToAnalyze() -> [MediaReference] {
        var indices: [String: Int] = [:]
        var result: [MediaReference] = []
        for (_, sequence) in projectSequences() {
            for clip in spineItems(of: sequence) {
                guard !Self.isRetimed(clip), clip.attr("enabled") != "0",
                      let duration = Rational(fcpxml: clip.attr("duration")) else { continue }
                let ref: String, range: TimeRange
                if clip.name == "sync-clip", let source = syncAudioSource(clip) {
                    ref = source.assetID
                    range = TimeRange(source.coverage.start - source.fileToLocal.seconds,
                                      source.coverage.end - source.fileToLocal.seconds)
                } else if clip.name == "asset-clip", let id = clip.attr("ref") {
                    ref = id
                    let origin = Rational(fcpxml: assets[id]?.attr("start")) ?? .zero
                    let start = (Rational(fcpxml: clip.attr("start")) ?? origin) - origin
                    range = TimeRange(start.seconds, (start + duration).seconds)
                } else { continue }
                guard let asset = assets[ref] else { continue }
                let end = Rational(fcpxml: asset.attr("duration"))?.seconds ?? range.end
                let used = TimeRange(max(0, range.start), min(end, range.end))
                guard used.duration > 0 else { continue }
                if let index = indices[ref] {
                    result[index].ranges.append(used)
                    continue
                }
                indices[ref] = result.count
                result.append(MediaReference(
                    assetID: ref,
                    name: asset.attr("name") ?? clip.attr("name") ?? ref,
                    url: mediaURL(of: asset),
                    assetStart: Rational(fcpxml: asset.attr("start")) ?? .zero,
                    hasAudio: asset.attr("hasAudio") != "0", ranges: [used]))
            }
        }
        for i in result.indices { result[i].ranges = CutPlanner.mergeRanges(result[i].ranges) }
        return result
    }

    /// For a synchronized clip, finds the audio to listen to and how its file time
    /// lines up with the synced clip's own timeline.
    ///
    /// Prefers an audio-only clip inside it (the separate mic), otherwise the
    /// camera clip. Returns `fileToLocal` such that
    /// `syncClipTime = secondsIntoFile + fileToLocal`.
    private func syncAudioSource(_ sync: XMLElement) -> (assetID: String, fileToLocal: Rational, coverage: TimeRange)? {
        struct Candidate { var assetID: String; var shift: Rational; var audioOnly: Bool; var coverage: TimeRange }
        var candidates: [Candidate] = []
        let start = Rational(fcpxml: sync.attr("start")) ?? .zero
        guard let duration = Rational(fcpxml: sync.attr("duration")) else { return nil }
        func muted(_ element: XMLElement) -> Bool {
            let roles = element.elements(forName: "audio-role-source")
            return !roles.isEmpty && roles.allSatisfy { $0.attr("active") == "0" }
        }
        let mutedSources = Set(sync.elements(forName: "sync-source").filter(muted).compactMap { $0.attr("sourceID") })

        // `shift` turns a time in the current element's timeline into a time in the
        // child's media: childTime = parentTime + (child.start - child.offset).
        func walk(_ el: XMLElement, shift: Rational, coverage: TimeRange) {
            for case let child as XMLElement in el.children ?? [] {
                guard child.attr("enabled") != "0" else { continue }
                switch child.name {
                case "spine":
                    walk(child, shift: shift, coverage: coverage)
                case "asset-clip":
                    guard let ref = child.attr("ref"), let asset = assets[ref], !Self.isRetimed(child),
                          let length = Rational(fcpxml: child.attr("duration")) else { continue }
                    let assetStart = Rational(fcpxml: asset.attr("start")) ?? .zero
                    let start = Rational(fcpxml: child.attr("start")) ?? assetStart
                    let offset = Rational(fcpxml: child.attr("offset")) ?? .zero
                    let childShift = shift + (start - offset)
                    let local = offset - shift
                    let bounds = TimeRange(max(coverage.start, local.seconds), min(coverage.end, (local + length).seconds))
                    guard bounds.duration > 0 else { continue }
                    let sourceID = child.attr("srcID") ?? (el.name == "spine" ? "storyline" : ref)
                    if asset.attr("hasAudio") != "0", !muted(child), !mutedSources.contains(sourceID) {
                        candidates.append(Candidate(assetID: ref, shift: childShift,
                                                    audioOnly: asset.attr("hasVideo") != "1", coverage: bounds))
                    }
                    walk(child, shift: childShift, coverage: bounds)
                default:
                    continue
                }
            }
        }
        walk(sync, shift: .zero, coverage: TimeRange(start.seconds, (start + duration).seconds))

        guard let best = candidates.first(where: { $0.audioOnly }) ?? candidates.first,
              let asset = assets[best.assetID] else { return nil }
        let assetStart = Rational(fcpxml: asset.attr("start")) ?? .zero
        // assetTime = file + assetStart = local + shift  →  local = file + assetStart - shift
        return (best.assetID, assetStart - best.shift, best.coverage)
    }

    /// Rewrites each project so only the `keep` ranges of each media file remain.
    /// - Parameter plans: cut plans keyed by asset ID. Clips whose asset has no
    ///   plan are left untouched.
    @discardableResult
    public func applyCuts(_ plans: [String: CutPlan], projectSuffix: String = " (AutoCut)") -> EditReport {
        var report = EditReport()

        for (project, sequence) in projectSequences() {
            let frame = frameDuration(of: sequence)
            guard let spine = sequence.elements(forName: "spine").first else { continue }
            let original = spineItems(of: sequence)
            guard !original.isEmpty else { continue }

            // Even a project whose edits are rejected must import as a new copy.
            let name = (project.attr("name") ?? "Project") + projectSuffix
            project.set("name", name)
            project.removeAttribute(forName: "uid")
            project.removeAttribute(forName: "id")
            project.removeAttribute(forName: "modDate")
            report.projectNames.append(name)
            let originalSeconds = (Rational(fcpxml: sequence.attr("duration")) ?? .zero).seconds
            report.originalSeconds += originalSeconds
            let previousReport = report
            let firstOffset = Rational(fcpxml: original[0].attr("offset")) ?? .zero

            // Where each transition sits relative to the end of the item before it
            // (usually minus half its length; 0 for a fade-in at the very start), so
            // it can be put back in the same place once the timeline is relaid.
            var transitionLead: [ObjectIdentifier: Rational] = [:]
            var previousEnd = firstOffset
            for item in original {
                let offset = Rational(fcpxml: item.attr("offset"))
                if item.name == "transition" {
                    if let offset { transitionLead[ObjectIdentifier(item)] = offset - previousEnd }
                } else if let offset {
                    previousEnd = offset + (Rational(fcpxml: item.attr("duration")) ?? .zero)
                }
            }

            // Build the new list of storyline items. Each entry remembers whether
            // it came from a clip we cut, so transitions next to cuts can be dropped.
            var rebuilt: [(element: XMLElement, wasCut: Bool)] = []
            for item in original {
                // Work out which plan applies and how file time maps to this item's timeline.
                var pieces: [XMLElement]? = nil
                switch item.name {
                case _ where item.attr("enabled") == "0": break
                case _ where (item.name == "asset-clip" || item.name == "sync-clip") && Self.isRetimed(item):
                    // A speed change means clip time no longer runs 1:1 with file time.
                    report.skippedClips.append(item.attr("name") ?? item.name ?? "clip")
                case "asset-clip":
                    if let ref = item.attr("ref"), let plan = plans[ref] {
                        let assetStart = Rational(fcpxml: assets[ref]?.attr("start")) ?? .zero
                        pieces = split(item, plan: plan, fileToLocal: assetStart,
                                       defaultStart: assetStart, stripAttachments: true,
                                       frame: frame, report: &report)
                    }
                case "sync-clip":
                    if let source = syncAudioSource(item), let plan = plans[source.assetID] {
                        // The synced clip's contents (camera + mic) stay intact; each piece
                        // is the same synced clip showing a different stretch of it.
                        pieces = split(item, plan: plan, fileToLocal: source.fileToLocal,
                                       defaultStart: .zero, stripAttachments: true,
                                       keepAssetIDs: [source.assetID], coverage: source.coverage,
                                       frame: frame, report: &report)
                    } else {
                        report.skippedClips.append(item.attr("name") ?? "synchronized clip")
                    }
                case "clip", "ref-clip", "mc-clip":
                    report.skippedClips.append(item.attr("name") ?? item.name ?? "clip")
                default:
                    break
                }

                if let pieces, !(pieces.count == 1 && pieces[0] === item) {
                    report.clipsCut += 1
                    report.piecesCreated += pieces.count
                    rebuilt.append(contentsOf: pieces.map { ($0, true) })
                    if pieces.isEmpty { rebuilt.append((XMLElement(name: "removed-marker"), true)) }
                } else {
                    rebuilt.append((item, false))
                }
            }

            // Drop transitions that touch a cut clip; their handles may no longer exist.
            var finalItems: [XMLElement] = []
            for (i, entry) in rebuilt.enumerated() {
                if entry.element.name == "removed-marker" { continue }
                if entry.element.name == "transition" {
                    let prevCut = i > 0 && rebuilt[i - 1].wasCut
                    let nextCut = i + 1 < rebuilt.count && rebuilt[i + 1].wasCut
                    if prevCut || nextCut { report.droppedTransitions += 1; continue }
                }
                finalItems.append(entry.element)
            }

            if report.clipsCut > previousReport.clipsCut && !finalItems.contains(where: {
                $0.name != "transition" && $0.name != "gap" && $0.attr("enabled") != "0"
            }) {
                report = previousReport
                report.newSeconds += originalSeconds
                report.warnings.append("\(name): kept the original timeline because the cuts would remove all clips. Check the silence threshold.")
                continue
            }

            // Lay the items end to end again.
            spine.setChildren(nil)
            var cursor = firstOffset
            for el in finalItems {
                let duration = Rational(fcpxml: el.attr("duration")) ?? .zero
                if el.name == "transition" {
                    let lead = transitionLead[ObjectIdentifier(el)] ?? (Rational.zero - Rational(duration.num, duration.den * 2))
                    el.set("offset", (cursor + lead).fcpxml)
                } else {
                    el.set("offset", cursor.fcpxml)
                    cursor = cursor + duration
                }
                spine.addChild(el)
            }
            let total = cursor - firstOffset
            sequence.set("duration", total.fcpxml)
            report.newSeconds += total.seconds
            if originalSeconds > 0 && total.seconds <= originalSeconds * 0.2 {
                report.warnings.append("\(name): at least 80% was removed. Review the edit before importing.")
            }
        }
        return report
    }

    public func xmlData() -> Data {
        // No pretty-printing: it can add whitespace inside title text.
        document.xmlData(options: [])
    }

    // MARK: - Helpers

    /// Splits one storyline item into the pieces that overlap the keep ranges.
    ///
    /// Works for any item whose `start`/`duration` select a stretch of its own
    /// timeline: a plain clip (timeline = the media's time) or a synchronized clip
    /// (timeline = the synced clip's internal time).
    /// - Parameters:
    ///   - fileToLocal: item time = seconds into the analysed file + this
    ///   - defaultStart: the item's start when the attribute is missing
    ///   - stripAttachments: remove markers, titles and connected clips, which would
    ///     otherwise be copied into every piece
    ///   - keepAssetIDs: for synchronized clips, the analysed recording, which is
    ///     never stripped
    private func split(_ item: XMLElement, plan: CutPlan, fileToLocal: Rational,
                       defaultStart: Rational, stripAttachments: Bool,
                       keepAssetIDs: Set<String> = [], coverage: TimeRange? = nil,
                       frame: Rational, report: inout EditReport) -> [XMLElement] {
        guard let itemDuration = Rational(fcpxml: item.attr("duration")) else { return [item] }
        let itemStart = Rational(fcpxml: item.attr("start")) ?? defaultStart
        let itemEnd = itemStart + itemDuration
        let shift = fileToLocal.seconds

        // Keep ranges in the item's own time. Where the analysed recording doesn't
        // cover the item (e.g. the mic started late), nothing is known, so keep it.
        var keep = plan.keep.map { TimeRange($0.start + shift, $0.end + shift) }
        let coveredStart = max(coverage?.start ?? itemStart.seconds, shift)
        let coveredEnd = min(coverage?.end ?? itemEnd.seconds, plan.duration.map { shift + $0 } ?? itemEnd.seconds)
        guard coveredEnd > coveredStart else { return [item] }
        if itemStart.seconds < coveredStart { keep.append(TimeRange(itemStart.seconds, coveredStart)) }
        if coveredEnd < itemEnd.seconds { keep.append(TimeRange(coveredEnd, itemEnd.seconds)) }
        keep = CutPlanner.mergeRanges(keep)

        // A tidied copy of the item that each piece is cloned from.
        let template = item.copy() as! XMLElement
        // Split-edit audio (J/L cuts) no longer lines up after cutting.
        template.removeAttribute(forName: "audioStart")
        template.removeAttribute(forName: "audioDuration")
        let dropped = !stripAttachments ? 0
            : item.name == "sync-clip" ? stripSyncClipAttachments(template, keep: keepAssetIDs)
            : stripTimedChildren(template)

        func clippedFrames(_ range: TimeRange) -> (Rational, Rational)? {
            let a = max(range.start, itemStart.seconds), b = min(range.end, itemEnd.seconds)
            guard b > a else { return nil }
            let start = Rational.snapped(seconds: a, origin: itemStart, frame: frame)
            let end = min(itemEnd, Rational.snapped(seconds: b, origin: itemStart, frame: frame))
            return start < end ? (start, end) : nil
        }

        var pieces: [XMLElement] = []
        for range in keep {
            guard let (start, end) = clippedFrames(range) else { continue }
            let piece = template.copy() as! XMLElement
            piece.set("start", start.fcpxml)
            piece.set("duration", (end - start).fcpxml)
            pieces.append(piece)
        }

        let unchanged = pieces.count == 1 && pieces[0].attr("start") == itemStart.fcpxml
            && pieces[0].attr("duration") == itemDuration.fcpxml
        if unchanged { return [item] }
        // A recording may appear several times, each with different in/out points.
        for cut in plan.cuts {
            let local = TimeRange(max(coveredStart, cut.range.start + shift), min(coveredEnd, cut.range.end + shift))
            guard clippedFrames(local) != nil else { continue }
            switch cut.reason {
            case .pause: report.pausesRemoved += 1
            case .filler: report.fillersRemoved += 1
            }
        }
        report.droppedAttachments += dropped
        return pieces
    }

    /// Removes children that sit at a time inside the clip (markers, keywords,
    /// connected clips, titles). Effects and adjustments are kept.
    private func stripTimedChildren(_ el: XMLElement) -> Int {
        let timedNames: Set<String> = ["marker", "chapter-marker", "keyword", "rating", "analysis-marker"]
        var removed = 0
        for (index, child) in (el.children ?? []).enumerated().reversed() {
            guard let c = child as? XMLElement else { continue }
            if timedNames.contains(c.name ?? "") || c.attr("offset") != nil || c.attr("lane") != nil {
                el.removeChild(at: index)
                removed += 1
            }
        }
        return removed
    }

    /// For a synchronized clip, removes only what was attached on top of it: markers,
    /// titles, and clips or storylines in lanes above it (B-roll). Its own contents
    /// stay: the main storyline, the sync settings, and clips below it, which is
    /// where Final Cut puts the separate mic recording.
    private func stripSyncClipAttachments(_ el: XMLElement, keep: Set<String>) -> Int {
        let timedNames: Set<String> = ["marker", "chapter-marker", "keyword", "rating", "analysis-marker"]
        var removed = 0
        for (index, child) in (el.children ?? []).enumerated().reversed() {
            guard let c = child as? XMLElement, let name = c.name else { continue }
            if let ref = c.attr("ref"), keep.contains(ref), name != "title" { continue }
            let lane = Int(c.attr("lane") ?? "") ?? 0
            if timedNames.contains(name) || name == "title" || lane > 0 {
                el.removeChild(at: index)
                removed += 1
            }
        }
        return removed
    }

    /// True for clips whose time doesn't run 1:1 with their media: a speed change
    /// (`timeMap`) or a frame rate conformed by changing speed.
    static func isRetimed(_ clip: XMLElement) -> Bool {
        if !clip.elements(forName: "timeMap").isEmpty { return true }
        return clip.elements(forName: "conform-rate").contains { $0.attr("scaleEnabled") != "0" }
    }

    /// (project, sequence) pairs — only real projects, not compound-clip sequences.
    private func projectSequences() -> [(XMLElement, XMLElement)] {
        guard let root = document.rootElement() else { return [] }
        var result: [(XMLElement, XMLElement)] = []
        func walk(_ el: XMLElement) {
            if el.name == "project" {
                for seq in el.elements(forName: "sequence") { result.append((el, seq)) }
                return
            }
            for child in el.children ?? [] { if let c = child as? XMLElement { walk(c) } }
        }
        walk(root)
        return result
    }

    private func spineItems(of sequence: XMLElement) -> [XMLElement] {
        guard let spine = sequence.elements(forName: "spine").first else { return [] }
        return (spine.children ?? []).compactMap { $0 as? XMLElement }
    }

    private func frameDuration(of sequence: XMLElement) -> Rational {
        if let id = sequence.attr("format"), let f = formats[id],
           let fd = Rational(fcpxml: f.attr("frameDuration")), fd.num > 0 {
            return fd
        }
        return Rational(1001, 30000)   // 29.97 fps fallback
    }

    private func mediaURL(of asset: XMLElement) -> URL? {
        // FCPXML 1.9+: <media-rep kind="original-media" src="file:///..."/>
        let reps = asset.elements(forName: "media-rep")
        let rep = reps.first { $0.attr("kind") == "original-media" } ?? reps.first
        guard let src = rep?.attr("src") ?? asset.attr("src") else { return nil }
        return URL(string: src)
    }
}

extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }

    func set(_ name: String, _ value: String) {
        if let a = attribute(forName: name) {
            a.stringValue = value
        } else {
            addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
        }
    }
}
