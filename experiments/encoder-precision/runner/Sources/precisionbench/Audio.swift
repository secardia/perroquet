import AVFoundation
import Foundation

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

let sampleRate = 16_000

func loadSamples(_ path: String) throws -> [Float] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = file.processingFormat
    guard Int(format.sampleRate) == sampleRate, format.channelCount == 1 else {
        throw BenchError(description: "\(path): expected 16 kHz mono, got \(format.sampleRate) Hz x \(format.channelCount)")
    }
    guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
        throw BenchError(description: "\(path): cannot allocate \(file.length) frames")
    }
    try file.read(into: buf)
    guard let channel = buf.floatChannelData else { throw BenchError(description: "\(path): no float samples") }
    return Array(UnsafeBufferPointer(start: channel[0], count: Int(buf.frameLength)))
}

/// speech_spans.json: `{"ranges": [[lo, hi], ...]}` in seconds.
struct SpeechSpans: Decodable {
    let ranges: [[Double]]
}

/// The speech ranges of 16 kHz mono `samples` joined by 0.15 s of silence. Mirrors `SpeechSpans.spliced(_:)` in
/// PerroquetCore (not a dependency: it pulls in KeyboardShortcuts). Equivalence rests on this being a line-by-line
/// mirror and on the spliced lengths matching trim-374's `kept_s` (see the "Coherence check" bullet of README.md).
func splice(_ samples: [Float], spansPath: String) throws -> [Float] {
    let spans = try JSONDecoder().decode(SpeechSpans.self, from: Data(contentsOf: URL(fileURLWithPath: spansPath)))
    let rate = Double(sampleRate)
    let gap = [Float](repeating: 0, count: Int(0.15 * rate))
    var out: [Float] = []
    for (index, range) in spans.ranges.enumerated() {
        let start = min(samples.count, Int((range[0] * rate).rounded()))
        let end = min(samples.count, Int((range[1] * rate).rounded()))
        if index > 0 { out += gap }
        out += samples[start..<max(start, end)]
    }
    return out
}
