import AVFoundation

/// Peak amplitudes of an audio file, for drawing its waveform.
public enum Waveform {
    /// Number of bars of a waveform.
    public static let bucketCount = 100
    private static let chunkFrames: AVAudioFrameCount = 32_768

    /// A file's waveform and its loudest sample.
    public struct Analysis: Sendable, Equatable {
        /// `bucketCount` peaks in 0…1, each the largest absolute sample of its slice of the file, scaled so the
        /// loudest slice is 1. Empty when the file cannot be read.
        public let peaks: [Float]
        /// Largest absolute sample of the whole file, 0 when it is silent or cannot be read.
        public let loudest: Float

        static let empty = Analysis(peaks: [], loudest: 0)
    }

    /// See `Analysis.peaks`. Runs off the calling actor.
    public static func peaks(of url: URL, buckets: Int = bucketCount) async -> [Float] {
        await analysis(of: url, buckets: buckets).peaks
    }

    /// Reads the file once for its peaks and its loudest sample. Runs off the calling actor.
    public static func analysis(of url: URL, buckets: Int = bucketCount) async -> Analysis {
        await Task.detached(priority: .userInitiated) { extract(url, buckets: buckets) }.value
    }

    nonisolated private static func extract(_ url: URL, buckets: Int) -> Analysis {
        guard buckets > 0, let file = try? AVAudioFile(forReading: url), file.length > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames)
        else { return .empty }
        let total = file.length
        var peaks = [Float](repeating: 0, count: buckets)
        var position: AVAudioFramePosition = 0
        while position < total {
            do { try file.read(into: buffer, frameCount: chunkFrames) } catch { return .empty }
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for index in 0..<count {
                    let bucket = min(buckets - 1, Int((position + AVAudioFramePosition(index)) * AVAudioFramePosition(buckets) / total))
                    let value = abs(samples[index])
                    if value > peaks[bucket] { peaks[bucket] = value }
                }
            }
            position += AVAudioFramePosition(count)
        }
        guard let loudest = peaks.max(), loudest > 0 else { return Analysis(peaks: peaks, loudest: 0) }
        return Analysis(peaks: peaks.map { $0 / loudest }, loudest: loudest)
    }
}
