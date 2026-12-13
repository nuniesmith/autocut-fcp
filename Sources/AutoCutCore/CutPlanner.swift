import Foundation

/// A time span in seconds from the start of a media file.
public struct TimeRange: Hashable, Sendable, CustomStringConvertible {
    public var start: Double
    public var end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    public var duration: Double { end - start }
    public var description: String { String(format: "%.2f–%.2f", start, end) }
}

/// One transcribed word with its timing (seconds from the start of the file).
public struct Word: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(_ text: String, _ start: Double, _ end: Double) {
        self.text = text; self.start = start; self.end = end
    }
}

/// Why a piece of audio is being removed — shown in the summary.
public enum CutReason: String, Sendable { case pause, filler }

public struct PlannedCut: Equatable, Sendable {
    public var range: TimeRange
    public var reason: CutReason
}

/// The result for one media file: what to keep and what was removed.
public struct CutPlan: Sendable {
    public var keep: [TimeRange]
    public var cuts: [PlannedCut]
    /// Length of the analysed recording, if known. Parts of a clip outside it are kept.
    public var duration: Double? = nil

    public init(keep: [TimeRange], cuts: [PlannedCut], duration: Double? = nil) {
        self.keep = keep; self.cuts = cuts; self.duration = duration
    }
    public var fillerCount: Int { cuts.filter { $0.reason == .filler }.count }
    public var pauseCount: Int { cuts.filter { $0.reason == .pause }.count }
    public var removedSeconds: Double { cuts.reduce(0) { $0 + $1.range.duration } }
}

/// Turns silences and transcribed words into a list of ranges to keep.
/// Pure logic with no Apple frameworks, so it can be unit-tested anywhere.
public enum CutPlanner {

    public static func plan(duration: Double,
                            silences: [TimeRange],
                            words: [Word],
                            settings: AutoCutSettings) -> CutPlan {
        var cuts: [PlannedCut] = []

        // 1. Long pauses, shrunk by the padding so a little breathing room stays.
        for s in silences where s.duration >= settings.minPause {
            let a = s.start <= 0 ? 0 : s.start + settings.padding          // no padding at file start
            let b = s.end >= duration ? duration : s.end - settings.padding // or at file end
            if b - a > 0.05 { cuts.append(PlannedCut(range: TimeRange(a, b), reason: .pause)) }
        }

        // 2. Filler words. Cut exactly the word, stretched a hair into neighbouring
        //    silence but never into the next or previous real word.
        if settings.cutFillers {
            for idx in fillerWordRanges(words, settings: settings) {
                let first = words[idx.lowerBound], last = words[idx.upperBound - 1]
                let prevEnd = idx.lowerBound > 0 ? words[idx.lowerBound - 1].end : 0
                let nextStart = idx.upperBound < words.count ? words[idx.upperBound].start : duration
                let a = max(prevEnd, first.start - 0.04)
                let b = min(nextStart, last.end + 0.04)
                if b > a { cuts.append(PlannedCut(range: TimeRange(a, b), reason: .filler)) }
            }
        }

        // Keep short speech even when it falls between two fillers. The word
        // timings and keep ranges are chronological, so each is visited once.
        let merged = merge(cuts)
        var keep = complement(of: merged.map(\.range), within: duration)
        var word = 0
        if !merged.isEmpty {
            keep.removeAll { range in
                guard range.duration < settings.minKeep else { return false }
                while word < words.count && words[word].end <= range.start { word += 1 }
                return word == words.count || words[word].start >= range.end
            }
        }
        // Each resulting gap contains one or more whole merged cuts.
        var index = 0
        let finalCuts = complement(of: keep, within: duration).map { gap in
            var reason = CutReason.pause
            while index < merged.count && merged[index].range.start < gap.end {
                if merged[index].reason == .filler { reason = .filler }
                index += 1
            }
            return PlannedCut(range: gap, reason: reason)
        }
        return CutPlan(keep: keep, cuts: finalCuts, duration: duration)
    }

    /// Lower-cases and strips punctuation: " Um," -> "um".
    public static func normalize(_ word: String) -> String {
        word.lowercased().unicodeScalars
            .filter { CharacterSet.letters.contains($0) || $0 == "'" }
            .map(String.init).joined()
    }

    /// Index ranges into `words` that are fillers (single words or multi-word phrases).
    static func fillerWordRanges(_ words: [Word], settings: AutoCutSettings) -> [Range<Int>] {
        let normalized = words.map { normalize($0.text) }
        let phrases = settings.extraFillers
            .map { $0.split(separator: " ").map { normalize(String($0)) }.filter { !$0.isEmpty } }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }   // longest phrase first

        var result: [Range<Int>] = []
        var i = 0
        while i < normalized.count {
            if normalized[i].isEmpty { i += 1; continue }
            if let phrase = phrases.first(where: { p in
                i + p.count <= normalized.count && Array(normalized[i..<i + p.count]) == p
            }) {
                result.append(i..<i + phrase.count)
                i += phrase.count
            } else if AutoCutSettings.defaultFillers.contains(normalized[i]) {
                result.append(i..<i + 1)
                i += 1
            } else {
                i += 1
            }
        }
        return result
    }

    static func merge(_ cuts: [PlannedCut]) -> [PlannedCut] {
        let sorted = cuts.sorted { $0.range.start < $1.range.start }
        var out: [PlannedCut] = []
        for c in sorted {
            if var last = out.last, c.range.start <= last.range.end {
                last.range.end = max(last.range.end, c.range.end)
                if c.reason == .filler { last.reason = .filler }
                out[out.count - 1] = last
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// Sorts and joins overlapping or touching ranges.
    static func mergeRanges(_ ranges: [TimeRange]) -> [TimeRange] {
        var out: [TimeRange] = []
        for r in ranges.sorted(by: { $0.start < $1.start }) {
            if var last = out.last, r.start <= last.end {
                last.end = max(last.end, r.end)
                out[out.count - 1] = last
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Invert sorted, non-overlapping ranges.
    static func complement(of ranges: [TimeRange], within duration: Double) -> [TimeRange] {
        var out: [TimeRange] = []
        var cursor = 0.0
        for r in ranges {
            if r.start > cursor { out.append(TimeRange(cursor, min(r.start, duration))) }
            cursor = max(cursor, r.end)
        }
        if cursor < duration { out.append(TimeRange(cursor, duration)) }
        return out.filter { $0.duration > 0 }
    }
}
