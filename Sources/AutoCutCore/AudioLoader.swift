import Foundation

public enum AudioLoaderError: LocalizedError {
    case noAudioTrack(String)
    case cannotRead(String, String)
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack(let name): return "\(name) has no audio track."
        case .cannotRead(let name, let why): return "Couldn't read audio from \(name): \(why)"
        case .unsupportedPlatform: return "Reading media needs macOS (AVFoundation)."
        }
    }
}

#if canImport(AVFoundation)
import AVFoundation

/// Decodes the audio of any video or audio file to 16 kHz mono floats — the format
/// Whisper expects. All audio tracks are mixed together.
public enum AudioLoader {
    public static let sampleRate: Double = 16_000

    public static func loadMono(url: URL, range: TimeRange) async throws -> [Float] {
        let name = url.lastPathComponent
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw AudioLoaderError.noAudioTrack(name) }

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) }
        catch { throw AudioLoaderError.cannotRead(name, error.localizedDescription) }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 16_000),
                                       end: CMTime(seconds: range.end, preferredTimescale: 16_000))

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioLoaderError.cannotRead(name, "unsupported audio format") }
        reader.add(output)
        guard reader.startReading() else {
            throw AudioLoaderError.cannotRead(name, reader.error?.localizedDescription ?? "unknown error")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int((range.duration * sampleRate).rounded()))
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            let status = chunk.withUnsafeMutableBytes { raw -> OSStatus in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            guard status == noErr else { throw AudioLoaderError.cannotRead(name, "couldn't copy audio samples") }
            samples.append(contentsOf: chunk)
        }
        if reader.status == .failed {
            throw AudioLoaderError.cannotRead(name, reader.error?.localizedDescription ?? "unknown error")
        }
        return samples
    }
}
#endif
