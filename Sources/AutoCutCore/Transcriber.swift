import Foundation

/// Anything that can turn audio into timed words.
public protocol SpeechTranscriber: AnyObject {
    /// - Parameter samples: 16 kHz mono audio.
    func words(for samples: [Float]) async throws -> [Word]
}

#if canImport(WhisperKit)
import WhisperKit
import CoreML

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
        let p = try await WhisperKit(WhisperKitConfig(model: model, segmentSeeker: PromptAlignment(), load: true))
        pipe = p
        return p
    }

    public func words(for samples: [Float]) async throws -> [Word] {
        let p = try await loadedPipe()
        try Task.checkCancellation()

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

        let results = try await p.transcribe(audioArray: samples, decodeOptions: options, callback: { _ in
            Task.isCancelled ? false : nil
        })
        try Task.checkCancellation()
        let duration = Float(samples.count) / 16_000
        let words = results.flatMap(\.segments).flatMap { $0.words ?? [] }
        return words.filter { $0.start >= 0 && $0.end > $0.start && $0.end <= duration + 0.02 }
            .map { Word($0.word, Double($0.start), Double($0.end)) }
    }
}

// WhisperKit 1.1.1 removes the previous-context token and prompt from the
// transcript, but leaves their rows in the word alignment matrix.
private struct PromptAlignment: SegmentSeeking {
    private let base = SegmentSeeker()

    func findSeekPointAndSegments(decodingResult: DecodingResult, options: DecodingOptions,
                                  allSegmentsCount: Int, currentSeek: Int, segmentSize: Int,
                                  sampleRate: Int, timeToken: Int, specialToken: Int,
                                  tokenizer: WhisperTokenizer) -> (Int, [TranscriptionSegment]?) {
        base.findSeekPointAndSegments(decodingResult: decodingResult, options: options,
                                      allSegmentsCount: allSegmentsCount, currentSeek: currentSeek,
                                      segmentSize: segmentSize, sampleRate: sampleRate, timeToken: timeToken,
                                      specialToken: specialToken, tokenizer: tokenizer)
    }

    func addWordTimestamps(segments: [TranscriptionSegment], alignmentWeights: MLMultiArray,
                           tokenizer: WhisperTokenizer, seek: Int, segmentSize: Int,
                           prependPunctuations: String, appendPunctuations: String,
                           lastSpeechTimestamp: Float, options: DecodingOptions,
                           timings: TranscriptionTimings) throws -> [TranscriptionSegment]? {
        let offset = options.promptTokens.map { $0.count + 1 } ?? 0
        let count = segments.reduce(0) { $0 + $1.tokens.count }
        guard count > 0 else { return segments }
        guard alignmentWeights.shape.count == 2, offset + count <= alignmentWeights.shape[0].intValue,
              alignmentWeights.dataType == .float16 else {
            throw WhisperError.segmentingFailed("Unexpected word alignment dimensions")
        }
        let columns = alignmentWeights.shape[1].intValue
        // Use Core ML's padded row stride. The borrowed view is consumed synchronously.
        return try alignmentWeights.withUnsafeMutableBytes { bytes, strides in
            guard let pointer = bytes.baseAddress, strides[1] == 1, strides[0] >= columns,
                  ((offset + count - 1) * strides[0] + columns) * 2 <= bytes.count else {
                throw WhisperError.segmentingFailed("Unexpected word alignment layout")
            }
            let aligned = try MLMultiArray(dataPointer: pointer.advanced(by: offset * strides[0] * 2),
                                           shape: [NSNumber(value: count), NSNumber(value: columns)],
                                           dataType: .float16, strides: strides.map { NSNumber(value: $0) })
            return try base.addWordTimestamps(segments: segments, alignmentWeights: aligned, tokenizer: tokenizer,
                                              seek: seek, segmentSize: segmentSize, prependPunctuations: prependPunctuations,
                                              appendPunctuations: appendPunctuations, lastSpeechTimestamp: lastSpeechTimestamp,
                                              options: options, timings: timings)
        }
    }
}
#endif
