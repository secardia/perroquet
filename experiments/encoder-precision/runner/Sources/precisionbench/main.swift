// Encoder-precision bench: transcribes the validated recordings with one Parakeet encoder precision, same ASR
// settings as the app. One precision per process so peak memory is not mixed.
// Usage: precisionbench --precision int8|int8-v2|int4 --manifest <manifest.json> --out <dir> [--limit N]
// Writes <dir>/<precision>.json (rows) and <dir>/<precision>.meta.json (encoder size, load time, peak footprint).
// Build in release.
import CoreML
import Darwin
import FluidAudio
import Foundation

let loadTimeoutS = 600.0

struct Entry: Decodable {
    let id: String
    let path: String
    let duration: Double
    let ref: String
    let annotatedOnRaw: Bool
    let spansPath: String?
    let prefilledByInt8: Bool

    enum CodingKeys: String, CodingKey {
        case id, path, duration, ref
        case annotatedOnRaw = "annotated_on_raw"
        case spansPath = "spans_path"
        case prefilledByInt8 = "prefilled_by_int8"
    }
}

struct Row: Encodable {
    let id: String
    let ref: String
    let hyp: String
    let duration: Double
    let splicedS: Double
    let time: Double
    let annotatedOnRaw: Bool
    let prefilledByInt8: Bool

    enum CodingKeys: String, CodingKey {
        case id, ref, hyp, duration, time
        case splicedS = "spliced_s"
        case annotatedOnRaw = "annotated_on_raw"
        case prefilledByInt8 = "prefilled_by_int8"
    }
}

struct Meta: Encodable {
    let precision: String
    var encoderFile: String
    var encoderBytes: Int?
    var loadS: Double?
    var peakFootprintBytes: Int?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case precision, error
        case encoderFile = "encoder_file"
        case encoderBytes = "encoder_bytes"
        case loadS = "load_s"
        case peakFootprintBytes = "peak_footprint_bytes"
    }
}

func peakFootprintBytes() -> Int {
    var info = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return Int(info.ri_lifetime_max_phys_footprint)
}

func directoryBytes(_ url: URL) -> Int {
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
    else { return 0 }
    var total = 0
    for case let file as URL in files {
        total += (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
    }
    return total
}

func seconds(_ d: Duration) -> Double {
    Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

func write(_ value: some Encodable, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    try encoder.encode(value).write(to: url)
}

func runBench() async throws {
    let args = CommandLine.arguments
    let usage = BenchError(
        description: "usage: precisionbench --precision int8|int8-v2|int4 --manifest <path> --out <dir> [--limit N]")
    func option(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    guard let precisionName = option("--precision"), let precision = ParakeetEncoderPrecision(rawValue: precisionName),
        let manifestPath = option("--manifest"), let outPath = option("--out")
    else { throw usage }
    var manifest = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
    if let limit = option("--limit") {
        guard let n = Int(limit), n > 0 else { throw usage }
        manifest = Array(manifest.prefix(n))
    }
    let outDir = URL(fileURLWithPath: outPath)
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let metaURL = outDir.appendingPathComponent("\(precisionName).meta.json")
    var meta = Meta(precision: precisionName, encoderFile: precision.encoderFileName)

    // A model that never finishes compiling for the ANE cannot be cancelled: record the failure and exit.
    var timedOut = meta
    timedOut.error = "model did not load within \(Int(loadTimeoutS)) s"
    let watchdog = DispatchWorkItem {
        try? write(timedOut, to: metaURL)
        exit(1)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + loadTimeoutS, execute: watchdog)

    let clock = ContinuousClock()
    let t0 = clock.now
    let manager = AsrManager()
    do {
        let models = try await AsrModels.downloadAndLoad(
            version: .v3, encoderPrecision: precision, encoderComputeUnits: .cpuAndNeuralEngine)
        try await manager.loadModels(models)
        var warm = try TdtDecoderState()
        _ = try await manager.transcribe([Float](repeating: 0, count: sampleRate), decoderState: &warm, language: nil)
    } catch {
        meta.error = "load failed: \(error.localizedDescription)"
        try write(meta, to: metaURL)
        throw error
    }
    watchdog.cancel()
    meta.loadS = seconds(t0.duration(to: clock.now))
    meta.encoderBytes = directoryBytes(
        AsrModels.defaultCacheDirectory(for: .v3).appendingPathComponent(precision.encoderFileName))

    var rows: [Row] = []
    for (index, entry) in manifest.enumerated() {
        var samples = try loadSamples(entry.path)
        if let spansPath = entry.spansPath { samples = try splice(samples, spansPath: spansPath) }
        let start = clock.now
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(samples, decoderState: &state, language: nil)
        let time = seconds(start.duration(to: clock.now))
        rows.append(
            Row(
                id: entry.id, ref: entry.ref, hyp: result.text, duration: entry.duration,
                splicedS: Double(samples.count) / Double(sampleRate), time: time,
                annotatedOnRaw: entry.annotatedOnRaw, prefilledByInt8: entry.prefilledByInt8))
        if (index + 1) % 50 == 0 { print("\(precisionName): \(index + 1)/\(manifest.count)") }
    }
    meta.peakFootprintBytes = peakFootprintBytes()
    try write(rows, to: outDir.appendingPathComponent("\(precisionName).json"))
    try write(meta, to: metaURL)
    print("\(precisionName): done, \(rows.count) rows")
}

do {
    try await runBench()
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
