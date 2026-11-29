import AppKit
import Foundation
import Observation

/// Coordinates recording, transcription, pasting and dataset storage.
@MainActor
@Observable
public final class DictationController {
    /// Phase of the dictation pipeline.
    public enum State: Equatable, Sendable {
        /// Waiting for the shortcut.
        case idle
        /// The microphone is capturing.
        case recording
        /// Transcribing and pasting the last recording.
        case transcribing

        /// Icon shown in the menu bar; recording keeps the parrot, since macOS already shows its own microphone indicator.
        var menuBarIcon: MenuBarIcon {
            switch self {
            case .idle, .recording: .idle
            case .transcribing: .transcribing
            }
        }
    }

    /// Recordings shorter than 0.3 s are accidental presses and are dropped.
    private static let minimumSamples = DatasetStore.sampleRate * 3 / 10

    /// UserDefaults key under which the recording mode is stored.
    private static let modeDefaultsKey = "recordingMode"

    /// UserDefaults key under which the "Save recordings" setting is stored.
    private static let saveRecordingsDefaultsKey = "saveRecordings"

    /// Icon shown in the menu bar: the one of `state` while busy; when idle, the cross right after a cancel,
    /// then a warning while there is a problem to show, otherwise the parrot.
    public var menuBarIcon: MenuBarIcon {
        guard state == .idle else { return state.menuBarIcon }
        if showsCancelled { return .cancelled }
        return problem == nil ? .idle : .problem
    }

    /// Problem to show outside the main window: a recording failure, else the model loading status or load failure
    /// while a retry is in progress, else the last ignored-press reason or error.
    public var problem: String? {
        if let recordingError { return recordingError }
        guard isRetryingModel, !transcriber.isReady else { return message }
        return transcriber.failureReason.map { String(localized: "Could not load the model: \($0)", bundle: .module) } ?? String(localized: "Loading the model…", bundle: .module)
    }

    /// Current phase of the pipeline.
    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    /// Text of the last non-empty dictation.
    public private(set) var lastText = ""
    /// Whether a cancelled dictation is still being acknowledged in the menu bar.
    private(set) var showsCancelled = false
    /// Last problem or reason a shortcut press was ignored, other than a recording failure.
    private(set) var message: String?
    /// Why the microphone could not record during the last dictation.
    public private(set) var recordingError: String?
    /// Shortcut presses refused because the model is still loading; the menu bar shakes the parrot at each one.
    public private(set) var refusedPressCount = 0

    /// How the shortcut drives recording; persisted on change.
    public var mode: RecordingMode {
        didSet { defaults.set(mode.rawValue, forKey: Self.modeDefaultsKey) }
    }

    /// Whether finished dictations are written to the dataset; persisted on change.
    public var saveRecordings: Bool {
        didSet { defaults.set(saveRecordings, forKey: Self.saveRecordingsDefaultsKey) }
    }

    /// Whether the last shortcut press relaunched model loading; `problem` then follows the transcriber's state.
    private var isRetryingModel = false

    private let recorder: AudioRecording
    private let transcriber: SpeechTranscribing
    private let paster: TextPasting
    private let store: RecordingStore
    private let speechDetector: SpeechDetecting?
    private let defaults: UserDefaults
    private let cancelledDuration: Duration
    /// Called on the main actor each time `state` changes.
    @ObservationIgnored var onStateChange: ((State) -> Void)?
    /// Incremented when a dictation starts or is cancelled, so a stale pipeline cannot touch the current one.
    @ObservationIgnored private var generation = 0
    /// Test hook: completes once the recorder of the previous dictation is released; a new recording waits for it.
    @ObservationIgnored private(set) var recorderRelease: Task<Void, Never>?
    /// Test hook: pending microphone start, kept so that a quick stop waits for it.
    @ObservationIgnored private(set) var recordingStart: Task<Void, Error>?
    /// Test hook: timer ending the cancelled acknowledgement.
    @ObservationIgnored private(set) var cancelledMark: Task<Void, Never>?
    /// Test hook: in-flight transcribe, paste and save task of the last dictation.
    @ObservationIgnored private(set) var pipeline: Task<Void, Never>?

    /// Creates the controller over the app's own collaborators; the mode is restored from the standard defaults.
    public convenience init(
        recorder: AudioRecorder,
        transcriber: Transcriber,
        paster: Paster,
        store: DatasetStore,
        speechDetector: SpeechDetector
    ) {
        self.init(
            using: recorder, transcriber: transcriber, paster: paster, store: store, speechDetector: speechDetector)
    }

    /// Creates a controller over its collaborators; the mode is restored from `defaults`.
    init(
        using recorder: AudioRecording,
        transcriber: SpeechTranscribing,
        paster: TextPasting,
        store: RecordingStore,
        speechDetector: SpeechDetecting? = nil,
        defaults: UserDefaults = .standard,
        cancelledDuration: Duration = .milliseconds(500)
    ) {
        self.recorder = recorder
        self.transcriber = transcriber
        self.paster = paster
        self.store = store
        self.speechDetector = speechDetector
        self.defaults = defaults
        self.cancelledDuration = cancelledDuration
        lastText = store.latestText() ?? ""
        mode = defaults.string(forKey: Self.modeDefaultsKey).flatMap(RecordingMode.init) ?? .tap
        saveRecordings = defaults.object(forKey: Self.saveRecordingsDefaultsKey) as? Bool ?? true
    }

    /// Puts the last dictation on the general pasteboard.
    public func copyLastText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastText, forType: .string)
    }

    /// Shortcut pressed.
    func hotkeyDown() {
        switch state {
        case .idle:
            beginRecording()
        case .recording:
            endRecording()
        case .transcribing:
            break
        }
    }

    /// Shortcut released.
    func hotkeyUp() {
        if state == .recording, mode == .hold {
            endRecording()
        }
    }

    private func beginRecording() {
        guard transcriber.isReady else {
            isRetryingModel = transcriber.retryIfFailed()
            message = nil
            if !isRetryingModel { refusedPressCount += 1 }
            return
        }
        isRetryingModel = false
        message = nil
        recordingError = nil
        cancelledMark?.cancel()
        showsCancelled = false
        generation += 1
        let id = generation
        let release = recorderRelease
        state = .recording
        recordingStart = Task { [weak self, recorder] in
            await release?.value
            do {
                try await recorder.start()
            } catch {
                self?.recordingFailed(error, generation: id)
                throw error
            }
        }
    }

    /// Abandons the dictation in progress: nothing is pasted, stored or shown. No-op when idle.
    func cancel() {
        switch state {
        case .idle:
            return
        case .recording:
            let start = recordingStart
            recorderRelease = Task { [recorder] in
                _ = try? await start?.value
                _ = recorder.stop()
            }
        case .transcribing:
            break
        }
        generation += 1
        state = .idle
        showsCancelled = true
        cancelledMark?.cancel()
        cancelledMark = Task { [cancelledDuration] in
            try? await Task.sleep(for: cancelledDuration)
            guard !Task.isCancelled else { return }
            showsCancelled = false
        }
    }

    private func recordingFailed(_ error: Error, generation id: Int) {
        guard state == .recording, id == generation else { return }
        recordingError = String(localized: "Could not start recording: \(error.localizedDescription)", bundle: .module)
        state = .idle
    }

    private func endRecording() {
        state = .transcribing
        let id = generation
        let start = recordingStart
        let stopped = Task { [recorder] () -> [Float]? in
            do {
                try await start?.value
            } catch {
                if id == generation { recordingError = String(localized: "Could not start recording: \(error.localizedDescription)", bundle: .module) }
                return nil
            }
            return recorder.stop()
        }
        recorderRelease = Task { _ = await stopped.value }
        pipeline = Task {
            let finished = await process(await stopped.value, generation: id)
            if id == generation { state = .idle }
            if let finished, saveRecordings { await save(finished.samples, finished.speech, finished.record) }
        }
    }

    private func process(
        _ samples: [Float]?, generation id: Int
    ) async -> (samples: [Float], speech: SpeechSpans?, record: TranscriptionRecord)? {
        guard let samples, samples.count >= Self.minimumSamples else { return nil }

        // The model hears only the speech; the whole audio when none is found or detection is unavailable.
        let speech = await speechDetector?.speechSpans(samples)
        let spliced = speech?.spliced(samples)
        let heard = spliced.flatMap { $0.count >= Self.minimumSamples ? $0 : nil }
        var record: TranscriptionRecord
        do {
            record = try await transcriber.transcribe(heard ?? samples)
            record.duration = Double(samples.count) / Double(DatasetStore.sampleRate)
            record.trim = heard.map { _ in SpeechSpans.method }
        } catch {
            if id == generation { message = String(localized: "Transcription failed: \(error.localizedDescription)", bundle: .module) }
            return nil
        }
        guard id == generation else { return nil }
        let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        record.text = text

        state = .idle
        lastText = text
        do {
            try await paster.paste(text)
        } catch {
            message = String(localized: "Could not paste: \(error.localizedDescription)", bundle: .module)
        }
        return (samples, heard == nil ? nil : speech, record)
    }

    private func save(_ samples: [Float], _ speech: SpeechSpans?, _ record: TranscriptionRecord) async {
        let store = store
        do {
            try await Task.detached { try store.save(samples: samples, speechSpans: speech, transcription: record) }
                .value
        } catch {
            message = String(localized: "Could not save the recording: \(error.localizedDescription)", bundle: .module)
        }
    }
}
