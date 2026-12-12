import Foundation

/// Everything the user can tune. All times are in seconds.
public struct AutoCutSettings: Codable, Equatable, Sendable {
    /// Pauses shorter than this are left alone. 0.5–0.8 s feels natural for YouTube.
    public var minPause: Double = 0.6
    /// Silence left on each side of speech so cuts don't sound clipped.
    public var padding: Double = 0.12
    /// Cut "um", "uh" and friends (needs the transcription model).
    public var cutFillers: Bool = true
    /// Extra words or phrases to treat as filler, e.g. ["you know", "like"]. Off by default
    /// because "like" is often a real word.
    public var extraFillers: [String] = []
    /// Kept pieces shorter than this get dropped (avoids one-frame flashes).
    public var minKeep: Double = 0.25
    /// Loudness below which audio counts as silence, in dBFS. `nil` = work it out
    /// from the recording's background noise (recommended).
    public var silenceThresholdDB: Double? = nil
    /// Whisper model. "small.en" is fast with good word timings; for better accuracy try
    /// "large-v3-v20240930_626MB".
    public var model: String = "small.en"
    /// Spoken language passed to Whisper.
    public var language: String = "en"

    public init() {}

    /// Built-in filler words, matched after lower-casing and stripping punctuation.
    public static let defaultFillers: Set<String> = [
        "um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "uhmm",
        "er", "erm", "ah", "ahh", "ahhh", "hmm", "hmmm", "mm", "mmm", "mhm",
    ]
}
