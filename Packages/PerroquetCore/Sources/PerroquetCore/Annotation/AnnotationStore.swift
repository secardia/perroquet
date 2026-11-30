import Foundation
import Observation

/// Review session over the pending recordings of the Perroquet dataset.
///
/// The queue holds pending recordings only, newest first, loaded page by page. Validating a recording takes
/// it out of the queue, deleting removes it from the dataset.
@MainActor
@Observable
public final class AnnotationStore {
    /// Loaded pending recordings, newest first.
    public var recordings: [DatasetRecording] { queue.recordings }
    /// Recording being reviewed; nil when no recording is pending (all-done state) or none matches the search.
    public private(set) var current: DatasetRecording?
    /// Text to edit for the current recording: its `transcription.txt`, read verbatim.
    public private(set) var currentText: String = ""
    /// Lazily read row details.
    public var rows: RecordingRows { queue.rows }
    /// Number of recordings waiting for review, from the folder listing.
    public var pendingCount: Int { queue.count }
    /// Whether more pending recordings can be loaded into the list.
    public var hasMore: Bool { queue.hasMore }
    /// Text of the search field, kept across page switches so it always matches the filtered list. Setting it
    /// does not filter: `search(_:)` does.
    public var searchText: String {
        get { queue.searchText }
        set { queue.searchText = newValue }
    }

    @ObservationIgnored private let dataset: DatasetStore
    @ObservationIgnored private let queue: RecordingQueue

    /// Opens a session on `dataset` with the default page size.
    public convenience init(dataset: DatasetStore) {
        self.init(dataset: dataset, pageSize: RecordingPage.defaultSize, scan: nil)
    }

    /// Opens a session on `dataset`, empty until the first `reload()` lists the pending folder.
    ///
    /// `scan` lists the pending ids newest first for `reload()`; tests replace it to control timing.
    init(
        dataset: DatasetStore,
        pageSize: Int = RecordingPage.defaultSize,
        scan: (@Sendable (DatasetStore) async -> [String])? = nil
    ) {
        self.dataset = dataset
        queue = RecordingQueue(dataset: dataset, status: .pending, pageSize: pageSize, scan: scan)
    }

    /// Loads the next page of pending recordings.
    public func loadMore() {
        queue.loadMore()
    }

    /// Returns whether the current recording was reached by an explicit action (save, delete,
    /// select) and should autoplay, then clears the request.
    public func takeAutoplayRequest() -> Bool {
        queue.takeAutoplayRequest()
    }

    /// Re-reads the dataset off the main actor so new dictations show up; does nothing when the dataset
    /// folders did not change or when a save or delete happened during the scan. When the newest shown recording
    /// just appeared, jumps to it; otherwise keeps the current recording when still shown, else opens the first.
    public func reload() async {
        await queue.reload(keeping: { current?.id }) { _, known in
            if let newest = queue.recordings.first, !known.contains(newest.id) {
                moveTo(newest, explicit: false)
            } else {
                keepOrOpenFirst()
            }
        }
    }

    /// Shows only the pending recordings whose transcription contains `text`, ignoring case; all of them when
    /// `text` is blank. Keeps the current recording when it is still shown, otherwise opens the first match.
    public func search(_ text: String) async {
        await queue.search(text, keeping: { current?.id })
        keepOrOpenFirst()
    }

    /// Writes `text` as the transcription of the current recording, moves it to Validated and
    /// advances to the next pending one. Throws on failure, leaving the position unchanged.
    public func save(_ text: String) throws {
        guard let current else { return }
        let next = queue.next(after: current.id)
        try dataset.validate(id: current.id, text: text)
        queue.remove(current.id)
        moveTo(next ?? queue.recordings.first, explicit: true)
    }

    /// Deletes the current recording from disk and advances to the next pending one. Throws on
    /// failure, leaving the position unchanged.
    public func delete() throws {
        guard let current else { return }
        let next = queue.next(after: current.id)
        try dataset.delete(id: current.id)
        queue.remove(current.id)
        moveTo(next ?? queue.recordings.first, explicit: true)
    }

    /// Goes to the pending recording `id` by a user action. No-op when it is the current one or not pending.
    public func select(_ id: String) {
        guard id != current?.id, let recording = queue.recording(id: id) else { return }
        moveTo(recording, explicit: true)
    }

    private func keepOrOpenFirst() {
        if let refreshed = queue.recording(id: current?.id) {
            current = refreshed
        } else {
            moveTo(queue.recordings.first, explicit: false)
        }
    }

    private func moveTo(_ recording: DatasetRecording?, explicit: Bool) {
        queue.requestAutoplay(explicit && recording != nil && recording?.id != current?.id)
        current = recording
        currentText = recording?.readTranscription() ?? ""
    }
}
