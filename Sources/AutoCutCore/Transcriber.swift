import Foundation

/// Anything that can turn audio into timed words.
public protocol SpeechTranscriber: AnyObject {
    /// - Parameter samples: 16 kHz mono audio.
    func words(for samples: [Float]) async throws -> [Word]
}

#if canImport(WhisperKit)
import WhisperKit

/// Runs Whisper on-device through WhisperKit (Core ML, uses the Neural Engine).
///
/// The first run downloads the model (small.en is about 0.5 GB) and compiles it
/// for the machine, which takes a minute or two. Later runs start quickly.
public final class WhisperTranscriber: SpeechTranscriber {
    private let model: String
    private let language: String
    private var pipe: WhisperKit?

    /// Plain Whisper tends to tidy up speech and leave "um" and "uh" out of the
    /// transcript. Starting it off with text full of fillers nudges it to write
    /// them down, which is what we need to find them.
    static let fillerPrompt = "Umm, so, uh, I was like, hmm... Okay, uh, let me, um, think. Ah, right."

    public init(model: String = "small.en", language: String = "en") {
        self.model = model
        self.language = language
    }

    /// Loads (and on first use downloads) the model. Call early to show progress.
    public func prepare() async throws {
        _ = try await loadedPipe()
    }

    private func loadedPipe() async throws -> WhisperKit {
        if let pipe { return pipe }
        let p = try await WhisperKit(WhisperKitConfig(model: model))
        pipe = p
        return p
    }

    public func words(for samples: [Float]) async throws -> [Word] {
        let p = try await loadedPipe()

        var options = DecodingOptions()
        options.task = .transcribe
        options.language = language
        options.wordTimestamps = true
        options.skipSpecialTokens = true
        options.chunkingStrategy = .vad   // needed for audio longer than 30 seconds
        if let tokenizer = p.tokenizer {
            options.promptTokens = tokenizer.encode(text: " " + Self.fillerPrompt)
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            options.usePrefillPrompt = true
        }

        let results = try await p.transcribe(audioArray: samples, decodeOptions: options)
        return results
            .flatMap { $0.segments }
            .flatMap { $0.words ?? [] }
            .map { Word($0.word, Double($0.start), Double($0.end)) }
    }
}
#endif
