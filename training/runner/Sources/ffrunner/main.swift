// Evaluation runner, same ASR settings as the app (PerroquetCore Transcriber / SpeechDetector / SpeechSpans).
//   ffrunner splice <manifest.json> <wavdir>
//       Silero spans exactly as the app (t 0.5, hysteresis 0.15, min speech 0.15 s, min silence 1 s, pad 1 s,
//       150 ms gaps), writes <wavdir>/<id>.wav (spliced, or whole audio when nothing is detected).
//   ffrunner transcribe <modeldir> <int8|int8v2> <manifest.json> <wavdir> <out.json>
//       AsrModels.loadLocal, ANE encoder, greedy, language nil, fresh decoder state per file.
//   ffrunner hold <modeldir> <int8|int8v2> <manifest.json> <wavdir>   (loads, transcribes, waits on stdin)
//   ffrunner bench <modeldir> <int8|int8v2> <manifest.json> <wavdir> <out.json>
//       Same as transcribe, plus load time and memory (phys_footprint, the figure jetsam and Xcode use).
// Build in release: FluidAudio's VAD config asserts in debug builds.
import AVFoundation
import CoreML
import FluidAudio
import Foundation

let rate = 16_000

struct Entry: Codable {
    let id: String
    let path: String
    let duration: Double
    let ref: String
    let annotated_on_raw: Bool
    let seed: String
}

struct Row: Codable {
    let id: String
    let ref: String
    let hyp: String
    let duration: Double
    let time: Double
    let annotated_on_raw: Bool
    let seed: String
}

struct Failure: Error, CustomStringConvertible { let description: String }

func load(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard file.processingFormat.sampleRate == Double(rate), file.processingFormat.channelCount == 1 else {
        throw Failure(description: "\(url.path): not 16 kHz mono")
    }
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buf)
    return Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
}

func save(_ samples: [Float], _ url: URL) throws {
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buf.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    try file.write(from: buf)
}

func spliced(_ samples: [Float], _ detected: [Range<Double>]) -> [Float]? {
    let duration = Double(samples.count) / Double(rate)
    func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
    let padded = detected.map { r(max(0, $0.lowerBound - 1.0))..<r(min(duration, $0.upperBound + 1.0)) }
    var merged: [Range<Double>] = []
    for range in padded.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
        if let last = merged.last, range.lowerBound <= last.upperBound {
            merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
        } else { merged.append(range) }
    }
    guard !merged.isEmpty else { return nil }
    let gap = [Float](repeating: 0, count: Int(0.15 * Double(rate)))
    var out: [Float] = []
    for (i, range) in merged.enumerated() {
        let s = min(samples.count, Int((range.lowerBound * Double(rate)).rounded()))
        let e = min(samples.count, Int((range.upperBound * Double(rate)).rounded()))
        if i > 0 { out += gap }
        out += samples[s..<max(s, e)]
    }
    return out
}

func splice(_ manifest: [Entry], _ wavDir: URL) async throws {
    try FileManager.default.createDirectory(at: wavDir, withIntermediateDirectories: true)
    let vad = try await VadManager()
    let threshold: Float = 0.5, hysteresis: Float = 0.15
    let config = VadSegmentationConfig(
        minSpeechDuration: 0.15, minSilenceDuration: 1.0, maxSpeechDuration: 3600, speechPadding: 0,
        silenceThresholdForSplit: max(0.3, threshold - hysteresis), negativeThreshold: threshold - hysteresis,
        negativeThresholdOffset: hysteresis)
    var whole = 0
    for (i, e) in manifest.enumerated() {
        let samples = try load(URL(fileURLWithPath: e.path))
        let probs = try await vad.process(samples)
        let segs = await vad.segmentSpeech(from: probs, totalSamples: samples.count, config: config)
        let out = spliced(samples, segs.map { $0.startTime..<$0.endTime })
        if out == nil { whole += 1 }
        try save(out ?? samples, wavDir.appendingPathComponent("\(e.id).wav"))
        if i % 50 == 0 { print("splice \(i)/\(manifest.count)") }
    }
    print("spliced \(manifest.count) files, \(whole) kept whole (no speech found)")
}

func transcribe(_ modelDir: URL, _ precision: String, _ manifest: [Entry], _ wavDir: URL, _ out: URL) async throws {
    let enc: ParakeetEncoderPrecision = precision == "int8v2" ? .int8V2 : .int8
    let models = try AsrModels.loadLocal(
        from: modelDir, version: .v3, encoderPrecision: enc, encoderComputeUnits: .cpuAndNeuralEngine)
    let asr = AsrManager()
    try await asr.loadModels(models)
    var warm = try TdtDecoderState()
    _ = try await asr.transcribe([Float](repeating: 0, count: rate), decoderState: &warm, language: nil)
    var rows: [Row] = []
    let clock = ContinuousClock()
    for (i, e) in manifest.enumerated() {
        let samples = try load(wavDir.appendingPathComponent("\(e.id).wav"))
        var state = try TdtDecoderState()
        var text = ""
        let t = try await clock.measure {
            text = try await asr.transcribe(samples, decoderState: &state, language: nil).text
        }
        rows.append(Row(id: e.id, ref: e.ref, hyp: text, duration: e.duration,
                        time: Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18,
                        annotated_on_raw: e.annotated_on_raw, seed: e.seed))
        if i % 50 == 0 { print("transcribe \(i)/\(manifest.count)") }
    }
    let enc2 = JSONEncoder()
    enc2.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    try enc2.encode(rows).write(to: out)
    print("wrote \(rows.count) rows to \(out.path)")
}

func footprint() -> (now: Double, peak: Double) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
}

/// System-wide wired + anonymous + compressed memory: catches the ANE buffers held by aned, outside our process.
func systemMB() -> Double {
    var vm = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    let pages = UInt64(vm.wire_count) + UInt64(vm.internal_page_count) + UInt64(vm.compressor_page_count)
    return Double(pages * UInt64(sysconf(Int32(_SC_PAGESIZE)))) / 1_048_576
}

struct Bench: Codable {
    let model: String, precision: String
    let sysBefore: Double, sysLoaded: Double, sysAfter: Double
    let mbBefore: Double, mbLoaded: Double, mbAfter: Double, mbPeak: Double
    let loadSeconds: Double, warmSeconds: Double
    let times: [Double], durations: [Double]
}

func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

func bench(_ modelDir: URL, _ precision: String, _ manifest: [Entry], _ wavDir: URL, _ out: URL) async throws {
    let audio = try manifest.map { try load(wavDir.appendingPathComponent("\($0.id).wav")) }
    try await Task.sleep(for: .seconds(2))
    let sysBefore = systemMB(), before = footprint().now
    let clock = ContinuousClock()
    let enc: ParakeetEncoderPrecision = precision == "int8v2" ? .int8V2 : .int8
    let asr = AsrManager()
    let loadT = try await clock.measure {
        let models = try AsrModels.loadLocal(
            from: modelDir, version: .v3, encoderPrecision: enc, encoderComputeUnits: .cpuAndNeuralEngine)
        try await asr.loadModels(models)
    }
    try await Task.sleep(for: .seconds(2))
    let loaded = footprint().now, sysLoaded = systemMB()
    let warmT = try await clock.measure {
        var warm = try TdtDecoderState()
        _ = try await asr.transcribe([Float](repeating: 0, count: rate), decoderState: &warm, language: nil)
    }
    var times: [Double] = []
    for samples in audio {
        var state = try TdtDecoderState()
        times.append(seconds(try await clock.measure {
            _ = try await asr.transcribe(samples, decoderState: &state, language: nil)
        }))
    }
    let end = footprint(), sysAfter = systemMB()
    let b = Bench(model: modelDir.lastPathComponent, precision: precision,
                  sysBefore: sysBefore, sysLoaded: sysLoaded, sysAfter: sysAfter, mbBefore: before, mbLoaded: loaded,
                  mbAfter: end.now, mbPeak: end.peak, loadSeconds: seconds(loadT), warmSeconds: seconds(warmT),
                  times: times, durations: audio.map { Double($0.count) / Double(rate) })
    try JSONEncoder().encode(b).write(to: out)
    print(String(format: "%@ %@ load %.2fs, footprint +%.0f MB (peak %.0f), system +%.0f MB loaded, +%.0f after run",
                 b.model, precision, b.loadSeconds, end.now - before, end.peak, sysLoaded - sysBefore,
                 sysAfter - sysBefore))
}

let a = CommandLine.arguments
func manifest(_ p: String) throws -> [Entry] {
    try JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(fileURLWithPath: p)))
}
switch a.count > 1 ? a[1] : "" {
case "splice" where a.count == 4:
    try await splice(try manifest(a[2]), URL(fileURLWithPath: a[3]))
case "transcribe" where a.count == 7:
    try await transcribe(URL(fileURLWithPath: a[2]), a[3], try manifest(a[4]), URL(fileURLWithPath: a[5]),
                         URL(fileURLWithPath: a[6]))
case "bench" where a.count == 7:
    try await bench(URL(fileURLWithPath: a[2]), a[3], try manifest(a[4]), URL(fileURLWithPath: a[5]),
                    URL(fileURLWithPath: a[6]))
case "hold" where a.count == 6:
    // Load, transcribe the given files, then wait on stdin so another tool can read aned's memory.
    let enc: ParakeetEncoderPrecision = a[3] == "int8v2" ? .int8V2 : .int8
    let asr = AsrManager()
    try await asr.loadModels(try AsrModels.loadLocal(
        from: URL(fileURLWithPath: a[2]), version: .v3, encoderPrecision: enc, encoderComputeUnits: .cpuAndNeuralEngine))
    for e in try manifest(a[4]) {
        var state = try TdtDecoderState()
        _ = try await asr.transcribe(try load(URL(fileURLWithPath: a[5]).appendingPathComponent("\(e.id).wav")),
                                     decoderState: &state, language: nil)
    }
    print("ready"); fflush(stdout)
    _ = readLine()
default:
    print("usage: ffrunner splice <manifest> <wavdir> | transcribe <modeldir> <int8|int8v2> <manifest> <wavdir> <out.json>")
    exit(2)
}
