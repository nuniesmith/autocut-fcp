import AVFoundation
import CoreImage

typealias Span = Range<Double>

extension Range where Bound == Double {
    var times: CMTimeRange {
        CMTimeRange(start: CMTime(seconds: lowerBound, preferredTimescale: 60000),
                    end: CMTime(seconds: upperBound, preferredTimescale: 60000))
    }

    func keeping(excluding cuts: [Span]) -> [Span] {
        var start = lowerBound
        var result = [Span]()
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) where cut.overlaps(self) {
            if start < cut.lowerBound { result.append(start..<cut.lowerBound) }
            start = Swift.max(start, cut.upperBound)
        }
        if start < upperBound { result.append(start..<upperBound) }
        return result
    }
}

struct Framing: Equatable {
    var zoom = 1.0
    var x = 0.0
    var y = 0.0
    var transparent = false

    func composition(_ asset: AVAsset) throws -> AVVideoComposition {
        func image(_ name: String) throws -> CIImage {
            let url = Bundle.main.url(forResource: name, withExtension: "png") ?? URL(fileURLWithPath: "Assets/\(name).png")
            guard let image = CIImage(contentsOf: url) else { throw CocoaError(.fileReadCorruptFile) }
            return image
        }
        let canvas = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let background = transparent ? CIImage.empty() : try image("Gold")
        let phone = try image("Phone").transformed(by: .init(translationX: 1230, y: 56))
        let screen = CGRect(x: 1500, y: 202, width: 840, height: 1812)
        // Keep the square corners underneath the bezel, away from the outer shadow.
        guard let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: screen), "inputRadius": 145, "inputColor": CIColor.white
        ])?.outputImage else { throw CocoaError(.featureUnsupported) }
        let video = AVMutableVideoComposition(asset: asset) { request in
            let input = request.sourceImage
            let scale = max(screen.width / input.extent.width, screen.height / input.extent.height) * zoom
            let scaled = input.transformed(by: .init(scaleX: scale, y: scale))
            let dx = screen.midX - scaled.extent.midX + x * (scaled.extent.width - screen.width) / 2
            let dy = screen.midY - scaled.extent.midY + y * (scaled.extent.height - screen.height) / 2
            let content = scaled.transformed(by: .init(translationX: dx, y: dy))
                .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            request.finish(with: phone.composited(over: content).composited(over: background).cropped(to: canvas), context: nil)
        }
        video.renderSize = canvas.size
        video.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        video.frameDuration = CMTime(value: 1, timescale: 30)
        return video
    }
}

enum PhoneMovie {
    static func export(_ asset: AVAsset, spans: [Span], framing: Framing, mute: Bool, to url: URL,
                       progress: @escaping @MainActor (Float) -> Void) async throws {
        let movie = AVMutableComposition()
        for span in spans {
            try await movie.insertTimeRange(span.times, of: asset, at: movie.duration)
        }
        if mute { for track in movie.tracks(withMediaType: .audio) { movie.removeTrack(track) } }
        let preset = framing.transparent ? AVAssetExportPresetAppleProRes4444LPCM : AVAssetExportPresetAppleProRes422LPCM
        guard let session = AVAssetExportSession(asset: movie, presetName: preset) else { throw CocoaError(.featureUnsupported) }
        session.videoComposition = try framing.composition(movie)
        session.outputURL = url
        session.outputFileType = .mov
        let monitor = Task {
            while !Task.isCancelled {
                await progress(session.progress)
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { monitor.cancel() }
        try Task.checkCancellation()
        await withTaskCancellationHandler { await session.export() } onCancel: { session.cancelExport() }
        if session.status != .completed { throw session.error ?? CancellationError() }
    }

    // Compare small grayscale samples once per second. Leave a second on both ends.
    static func idle(_ asset: AVAsset, duration: Double) async throws -> [Span] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 96, height: 96)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 4)
        var last = [UInt8]()
        var result = [Span]()
        var start = 0
        for second in 0..<Int(duration) {
            try Task.checkCancellation()
            let (frame, _) = try await generator.image(at: CMTime(value: Int64(second), timescale: 1))
            var pixels = [UInt8](repeating: 0, count: 48 * 96)
            try pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: 48, height: 96, bitsPerComponent: 8,
                    bytesPerRow: 48, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { throw CocoaError(.featureUnsupported) }
                context.draw(frame, in: CGRect(x: 0, y: 0, width: 48, height: 96))
            }
            if zip(last, pixels).filter({ abs(Int($0) - Int($1)) > 10 }).count > 20 || second == Int(duration) - 1 {
                if second - start >= 5 { result.append(Double(start + 1)..<Double(second - 1)) }
                start = second
            }
            last = pixels
        }
        return result
    }
}
