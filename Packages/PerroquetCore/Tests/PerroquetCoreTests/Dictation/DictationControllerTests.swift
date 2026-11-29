import XCTest
@testable import PerroquetCore

@MainActor
final class DictationControllerTests: XCTestCase {
    private final class Fakes {
        var ready = true
        var samples: [Float] = [Float](repeating: 0.1, count: DatasetStore.sampleRate)
        var failed = false
        var retries = 0
        var failureReason: String?
        var text = " hello "
        var events: [String] = []
        var pasted: [String] = []
        var saved: [TranscriptionRecord] = []
        var speech = SpeechSpans(detected: [0..<1], duration: 1)
        var savedSpeech: [SpeechSpans?] = []
        var heard: [[Float]] = []
        var transcribeError: Error?
        var recordError: Error?
        var storeError: Error?
        var latest: String?
        var holdTranscription = false
        var onPaste: (() -> Void)?
        var transcriptionGate: CheckedContinuation<Void, Never>?
    }

    private struct Recorder: AudioRecording {
        let fakes: Fakes
        func start() async throws {
            if let error = fakes.recordError { throw error }
            fakes.events.append("start")
        }
        func stop() -> [Float] { fakes.events.append("stop"); return fakes.samples }
    }

    private struct Transcribe: SpeechTranscribing {
        let fakes: Fakes
        var isReady: Bool { fakes.ready }
        var failureReason: String? { fakes.failureReason }
        func retryIfFailed() -> Bool {
            if fakes.failed { fakes.retries += 1 }
            return fakes.failed
        }
        func transcribe(_ samples: [Float]) async throws -> TranscriptionRecord {
            fakes.heard.append(samples)
            if fakes.holdTranscription {
                await withCheckedContinuation { fakes.transcriptionGate = $0 }
            }
            if let error = fakes.transcribeError { throw error }
            return TranscriptionRecord(
                text: fakes.text, duration: 1, modelIdentifier: "m")
        }
    }

    private struct Paste: TextPasting {
        let fakes: Fakes
        func paste(_ text: String) async throws {
            fakes.pasted.append(text)
            fakes.onPaste?()
        }
    }

    private struct Store: RecordingStore, @unchecked Sendable {
        let fakes: Fakes
        func save(samples: [Float], speechSpans: SpeechSpans?, transcription: TranscriptionRecord) throws {
            if let error = fakes.storeError { throw error }
            fakes.saved.append(transcription)
            fakes.savedSpeech.append(speechSpans)
        }
        func latestText() -> String? { fakes.latest }
    }

    private struct Detect: SpeechDetecting, @unchecked Sendable {
        let fakes: Fakes
        func speechSpans(_ samples: [Float]) async -> SpeechSpans? { fakes.speech }
    }

    private func make(
        mode: RecordingMode? = nil, latest: String? = nil, defaults: UserDefaults? = nil,
        cancelledDuration: Duration = .seconds(1)
    ) -> (DictationController, Fakes) {
        let fakes = Fakes()
        fakes.latest = latest
        let defaults = defaults ?? makeDefaults()
        let controller = DictationController(
            using: Recorder(fakes: fakes), transcriber: Transcribe(fakes: fakes), paster: Paste(fakes: fakes),
            store: Store(fakes: fakes), speechDetector: Detect(fakes: fakes), defaults: defaults,
            cancelledDuration: cancelledDuration)
        if let mode { controller.mode = mode }
        return (controller, fakes)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func settle(_ controller: DictationController) async {
        await controller.pipeline?.value
    }

    func testTapTogglesAndPastesAndStores() async {
        let (controller, fakes) = make(mode: .tap)
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .recording)
        controller.hotkeyUp()
        XCTAssertEqual(controller.state, .recording)
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .transcribing)
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(fakes.events, ["start", "stop"])
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(fakes.saved.map(\.text), ["hello"])
        XCTAssertEqual(controller.lastText, "hello")
    }

    func testSavesTheSpeechSpansWithTheRawAudio() async {
        let (controller, fakes) = make(mode: .tap)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.savedSpeech, [fakes.speech])
    }

    func testTranscribesOnlyTheSpeechAndStoresTheRawDuration() async {
        let (controller, fakes) = make(mode: .tap)
        let rate = DatasetStore.sampleRate
        fakes.samples = (0..<6 * rate).map { Float($0) } as [Float]
        fakes.speech = SpeechSpans(detected: [1..<1.5, 4.5..<5], duration: 6)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.heard, [fakes.speech?.spliced(fakes.samples)])
        XCTAssertEqual(fakes.heard.first?.count, 5 * rate + Int(SpeechSpans.spliceGap * Double(rate)))
        XCTAssertEqual(fakes.saved.map(\.trim), [SpeechSpans.method])
        XCTAssertEqual(fakes.saved.map(\.duration), [6])
    }

    func testTranscribesTheWholeAudioWhenTheSplicedSpeechIsTooShort() async {
        let (controller, fakes) = make(mode: .tap)
        let rate = DatasetStore.sampleRate
        fakes.samples = [Float](repeating: 0.1, count: rate / 2)
        fakes.speech = SpeechSpans(detected: [5..<6], duration: 10)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.heard, [fakes.samples])
        XCTAssertEqual(fakes.saved.map(\.trim), [nil])
        XCTAssertEqual(fakes.savedSpeech, [nil])
    }

    func testTranscribesTheWholeAudioWhenNoSpeechIsFound() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.speech = nil
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.heard, [fakes.samples])
        XCTAssertEqual(fakes.saved.map(\.trim), [nil])
    }

    func testSavesTheRawAudioAloneWhenNoSpeechIsFound() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.speech = nil
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.savedSpeech, [nil])
        XCTAssertEqual(fakes.saved.map(\.text), ["hello"])
    }

    func testHoldStartsOnDownStopsOnUp() async {
        let (controller, fakes) = make(mode: .hold)
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .recording)
        controller.hotkeyUp()
        XCTAssertEqual(controller.state, .transcribing)
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(fakes.events, ["start", "stop"])
        XCTAssertEqual(fakes.pasted, ["hello"])
    }

    func testHoldSecondPressStopsRecording() async {
        let (controller, fakes) = make(mode: .hold)
        controller.hotkeyDown()
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .transcribing)
        await settle(controller)
        XCTAssertEqual(fakes.pasted, ["hello"])
    }

    func testFailedModelRetriesInsteadOfRecording() {
        let (controller, fakes) = make()
        fakes.ready = false
        fakes.failed = true
        controller.hotkeyDown()
        XCTAssertEqual(fakes.retries, 1)
        XCTAssertEqual(controller.refusedPressCount, 0)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.problem, "Loading the model…")
        XCTAssertTrue(fakes.events.isEmpty)
    }

    func testRetryProblemFollowsTranscriberState() {
        let (controller, fakes) = make()
        fakes.ready = false
        fakes.failed = true
        controller.hotkeyDown()
        XCTAssertEqual(controller.problem, "Loading the model…")
        fakes.failed = false
        fakes.failureReason = "offline"
        XCTAssertEqual(controller.problem, "Could not load the model: offline")
        fakes.failureReason = nil
        fakes.ready = true
        XCTAssertNil(controller.problem)
        XCTAssertEqual(controller.menuBarIcon, .idle)
    }

    func testShortRecordingIsDroppedSilently() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.samples = [Float](repeating: 0.1, count: DatasetStore.sampleRate * 3 / 10 - 1)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(fakes.pasted.isEmpty)
        XCTAssertTrue(fakes.saved.isEmpty)
        XCTAssertNil(controller.message)
    }

    func testPressWhileModelLoadsShakesParrotWithoutAlert() {
        let (controller, fakes) = make(mode: .tap)
        XCTAssertEqual(controller.menuBarIcon, .idle)
        fakes.ready = false
        controller.hotkeyDown()
        controller.hotkeyDown()
        XCTAssertEqual(controller.refusedPressCount, 2)
        XCTAssertEqual(controller.menuBarIcon, .idle)
        XCTAssertNil(controller.problem)
        fakes.ready = true
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .recording)
        XCTAssertEqual(controller.menuBarIcon, .idle)
        XCTAssertNil(controller.problem)
    }

    func testCrossWinsOverAlertDuringCancelAcknowledgement() {
        let (controller, fakes) = make(mode: .tap)
        fakes.ready = false
        controller.hotkeyDown()
        fakes.ready = true
        controller.hotkeyDown()
        controller.cancel()
        XCTAssertEqual(controller.menuBarIcon, .cancelled)
    }

    func testSaveSkippedWhenSettingIsOff() async {
        let (controller, fakes) = make(mode: .tap)
        controller.saveRecordings = false
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(controller.lastText, "hello")
        XCTAssertTrue(fakes.saved.isEmpty)
    }

    func testSaveRecordingsDefaultsToTrueAndPersists() {
        let defaults = makeDefaults()
        let (first, _) = make(defaults: defaults)
        XCTAssertTrue(first.saveRecordings)
        first.saveRecordings = false
        let (second, _) = make(defaults: defaults)
        XCTAssertFalse(second.saveRecordings)
    }

    func testIgnoredWhileTranscribing() async {
        let (controller, fakes) = make(mode: .tap)
        controller.hotkeyDown()
        controller.hotkeyDown()
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .transcribing)
        await settle(controller)
        XCTAssertEqual(fakes.events, ["start", "stop"])
    }

    func testIgnoredWhenModelNotReady() {
        let (controller, fakes) = make(mode: .tap)
        fakes.ready = false
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.refusedPressCount, 1)
        XCTAssertTrue(fakes.events.isEmpty)
    }

    func testEmptyTextDoesNothing() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.text = "  \n "
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertTrue(fakes.pasted.isEmpty)
        XCTAssertTrue(fakes.saved.isEmpty)
        XCTAssertEqual(controller.lastText, "")
        XCTAssertEqual(controller.state, .idle)
    }

    func testStoreFailureStillPastesAndReports() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.storeError = CocoaError(.fileWriteUnknown)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(controller.lastText, "hello")
        XCTAssertNotNil(controller.message)
    }

    func testTranscriptionFailureReportsAndReturnsToIdle() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.transcribeError = CocoaError(.fileReadUnknown)
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNotNil(controller.message)
        XCTAssertTrue(fakes.pasted.isEmpty)
    }

    func testRecordingStartFailureReturnsToIdleImmediately() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.recordError = CocoaError(.fileReadNoPermission)
        controller.hotkeyDown()
        _ = try? await controller.recordingStart?.value
        XCTAssertEqual(controller.state, .idle)
        XCTAssertNotNil(controller.recordingError)
        XCTAssertNil(controller.message)
        XCTAssertTrue(fakes.pasted.isEmpty)
    }

    func testStartsWithLatestStoredText() {
        let (controller, _) = make(latest: "previous dictation")
        XCTAssertEqual(controller.lastText, "previous dictation")
    }

    func testStartsEmptyWhenStoreIsEmpty() {
        let (controller, _) = make()
        XCTAssertEqual(controller.lastText, "")
    }

    func testModePersistsInDefaults() {
        let defaults = makeDefaults()
        XCTAssertEqual(make(defaults: defaults).0.mode, .tap)
        _ = make(mode: .hold, defaults: defaults)
        XCTAssertEqual(make(defaults: defaults).0.mode, .hold)
    }

    private func waitForTranscriptionGate(_ fakes: Fakes) async {
        while fakes.transcriptionGate == nil { await Task.yield() }
    }

    func testCancelWhileRecordingDiscardsAudio() async {
        let (controller, fakes) = make(mode: .tap, latest: "previous")
        controller.hotkeyDown()
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)
        _ = try? await controller.recordingStart?.value
        await controller.recorderRelease?.value
        XCTAssertEqual(fakes.events, ["start", "stop"])
        XCTAssertTrue(fakes.pasted.isEmpty)
        XCTAssertTrue(fakes.saved.isEmpty)
        XCTAssertEqual(controller.lastText, "previous")
    }

    func testCancelWhileTranscribingIgnoresResult() async {
        let (controller, fakes) = make(mode: .tap, latest: "previous")
        fakes.holdTranscription = true
        controller.hotkeyDown()
        controller.hotkeyDown()
        await waitForTranscriptionGate(fakes)
        XCTAssertEqual(controller.menuBarIcon, .transcribing)
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)
        fakes.transcriptionGate?.resume()
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(fakes.pasted.isEmpty)
        XCTAssertTrue(fakes.saved.isEmpty)
        XCTAssertEqual(controller.lastText, "previous")
    }

    func testCancelDuringPasteIsNoOp() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.onPaste = { [unowned controller] in controller.cancel() }
        controller.hotkeyDown()
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(fakes.saved.map(\.text), ["hello"])
        XCTAssertEqual(controller.lastText, "hello")
    }

    func testCancelWhenIdleIsNoOp() {
        let (controller, fakes) = make(mode: .tap)
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertTrue(fakes.events.isEmpty)
    }

    func testNewDictationAfterCancelWhileTranscribingWorks() async {
        let (controller, fakes) = make(mode: .tap)
        fakes.holdTranscription = true
        controller.hotkeyDown()
        controller.hotkeyDown()
        await waitForTranscriptionGate(fakes)
        let staleGate = fakes.transcriptionGate
        let stalePipeline = controller.pipeline
        fakes.transcriptionGate = nil
        controller.cancel()

        fakes.holdTranscription = false
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .recording)
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(controller.lastText, "hello")

        staleGate?.resume()
        await stalePipeline?.value
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(fakes.saved.count, 1)
    }

    func testNewDictationAfterCancelWhileRecordingWorks() async {
        let (controller, fakes) = make(mode: .tap)
        controller.hotkeyDown()
        controller.cancel()
        controller.hotkeyDown()
        XCTAssertEqual(controller.state, .recording)
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(fakes.pasted, ["hello"])
        XCTAssertEqual(fakes.events, ["start", "stop", "start", "stop"])
    }

    func testCancelShowsCrossThenIdleIcon() async {
        let (controller, _) = make(mode: .tap, cancelledDuration: .milliseconds(20))
        controller.hotkeyDown()
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.menuBarIcon, .cancelled)
        await controller.cancelledMark?.value
        XCTAssertEqual(controller.menuBarIcon, .idle)
    }

    func testNewDictationDuringCrossShowsParrotAndTimerDoesNotClobber() async {
        let (controller, _) = make(mode: .tap, cancelledDuration: .milliseconds(20))
        controller.hotkeyDown()
        controller.cancel()
        let mark = controller.cancelledMark
        controller.hotkeyDown()
        XCTAssertEqual(controller.menuBarIcon, .idle)
        await mark?.value
        XCTAssertEqual(controller.state, .recording)
        XCTAssertFalse(controller.showsCancelled)
        XCTAssertEqual(controller.menuBarIcon, .idle)
        controller.hotkeyDown()
        await settle(controller)
        XCTAssertEqual(controller.menuBarIcon, .idle)
    }
}
