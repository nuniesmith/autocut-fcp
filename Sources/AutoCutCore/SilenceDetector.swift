import Foundation

/// Finds quiet stretches in mono audio by measuring loudness in short frames.
public enum SilenceDetector {

    /// - Parameters:
    ///   - samples: mono audio, -1...1
    ///   - sampleRate: e.g. 16000
    ///   - thresholdDB: fixed threshold in dBFS, or nil to adapt to the background noise
    ///   - minDuration: shortest silence to report
    public static func detect(samples: [Float],
                              sampleRate: Double,
                              thresholdDB: Double? = nil,
                              minDuration: Double = 0.3) -> [TimeRange] {
        let frameLength = max(1, Int(sampleRate * 0.02))   // 20 ms frames
        let frameSeconds = Double(frameLength) / sampleRate
        let levels = frameLevelsDB(samples[...], frameLength: frameLength)
        return detect(levels: levels, frameSeconds: frameSeconds, total: Double(samples.count) / sampleRate,
                      thresholdDB: thresholdDB, minDuration: minDuration)
    }

    static func detect(levels: [Double], frameSeconds: Double, total: Double,
                       thresholdDB: Double?, minDuration: Double) -> [TimeRange] {
        guard !levels.isEmpty else { return [] }

        let threshold = thresholdDB ?? adaptiveThreshold(levels)

        var result: [TimeRange] = []
        var runStart: Int? = nil
        for (i, db) in levels.enumerated() {
            if db < threshold {
                if runStart == nil { runStart = i }
            } else if let s = runStart {
                appendRun(s, i, frameSeconds, minDuration, &result)
                runStart = nil
            }
        }
        if let s = runStart { appendRun(s, levels.count, frameSeconds, minDuration, &result) }

        // The last frame may be partial; clamp to the real length.
        if var last = result.last, last.end > total { last.end = total; result[result.count - 1] = last }
        return result
    }

    /// Loudness of each frame in dBFS (RMS).
    static func frameLevelsDB(_ samples: ArraySlice<Float>, frameLength: Int) -> [Double] {
        var levels: [Double] = []
        levels.reserveCapacity(samples.count / frameLength + 1)
        var i = samples.startIndex
        while i < samples.endIndex {
            let end = min(i + frameLength, samples.endIndex)
            var sum: Double = 0
            for j in i..<end { let v = Double(samples[j]); sum += v * v }
            let rms = (sum / Double(end - i)).squareRoot()
            levels.append(20 * log10(max(rms, 1e-9)))
            i = end
        }
        return levels
    }

    /// Picks a threshold a bit above the background noise, kept in a sane range.
    /// The quietest 10% of frames are taken as the noise floor; speech is usually
    /// 20–40 dB louder.
    static func adaptiveThreshold(_ levels: [Double]) -> Double {
        let sorted = levels.sorted()
        let floor = sorted[Int(Double(sorted.count - 1) * 0.10)]
        let speech = sorted[Int(Double(sorted.count - 1) * 0.90)]
        // A third of the way from noise to speech, but between -55 and -30 dBFS.
        let t = floor + (speech - floor) * 0.33
        return min(-30, max(-55, t))
    }

    private static func appendRun(_ s: Int, _ e: Int, _ frameSeconds: Double,
                                  _ minDuration: Double, _ out: inout [TimeRange]) {
        let r = TimeRange(Double(s) * frameSeconds, Double(e) * frameSeconds)
        if r.duration >= minDuration { out.append(r) }
    }
}
