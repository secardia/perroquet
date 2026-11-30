import Foundation
import Observation

/// Validated recordings of the Perroquet dataset, most recently validated first, with one selected for correction.
///
/// The order comes from the folder listing and the `validatedAt` of each `infos.json`; the text of each row is read
/// lazily by `RecordingRows`.
@MainActor
@Observable
public final class ValidatedStore {
    /// Loaded validated recordings, most recently validated first.
    public var recordings: [DatasetRecording] { queue.recordings }
    /// Id of the selected recording; nil when the list is empty.
    public private(set) var selectedID: String?
    /// Text of the selected recording, read verbatim.
    public private(set) var currentText = ""
    /// Lazily read row details.
    public var rows: RecordingRows { queue.rows }
    /// Number of validated recordings, from the folder listing.
    public var validatedCount: Int { queue.count }
    /// Whether more validated recordings can be loaded into the list.
    public var hasMore: Bool { queue.hasMore }
    /// Text of the search field, kept across page switches so it always matches the filtered list. Setting it
    /// does not filter: `search(_:)` does.
    public var searchText: String {
        get { queue.searchText }
        set { queue.searchText = newValue }
    }
    /// The selected recording.
    public var current: DatasetRecording? { queue.recording(id: selectedID) }

    @ObservationIgnored private let dataset: DatasetStore
    @ObservationIgnored private let queue: RecordingQueue

    /// Opens a session on `dataset` with the default page size.
    public convenience init(dataset: DatasetStore) {
        self.init(dataset: dataset, pageSize: RecordingPage.defaultSize, scan: nil)
    }

    /// Starts empty: the first `reload()` lists the dataset. `scan` lists validated ids most recently validated first.
    init(
        dataset: DatasetStore,
        pageSize: Int = RecordingPage.defaultSize,
        scan: (@Sendable (DatasetStore) async -> [String])? = nil
    ) {
        self.dataset = dataset
        queue = RecordingQueue(dataset: dataset, status: .validated, pageSize: pageSize, scan: scan)
    }

    /// Loads the next page of validated recordings.
    public func loadMore() {
        queue.loadMore()
    }

    /// Re-reads the dataset off the main actor; does nothing when the folders did not change or when a save or
    /// delete happened during the scan. Keeps the selection when it is still shown, otherwise selects the first.
    public func reload() async {
        await queue.reload(keeping: { selectedID }) { _, _ in keepOrSelectFirst() }
    }

    /// Shows only the validated recordings whose transcription contains `text`, ignoring case; all of them when
    /// `text` is blank. Keeps the selection when it is still shown, otherwise selects the first match.
    public func search(_ text: String) async {
        await queue.search(text, keeping: { selectedID })
        keepOrSelectFirst()
    }

    /// Selects a recording by a user action.
    public func select(_ id: String) {
        guard id != selectedID else { return }
        moveTo(id, explicit: true)
    }

    /// Returns whether the selection changed by a user action and should autoplay, then clears the request.
    public func takeAutoplayRequest() -> Bool {
        queue.takeAutoplayRequest()
    }

    /// Validates the selected recording again with `text`: its validation date becomes now, so it moves to the top
    /// of the list, and the recording that followed it is selected. Throws on failure, leaving the selection unchanged.
    public func save(_ text: String) throws {
        guard let current else { return }
        let next = queue.next(after: current.id)
        try dataset.validate(id: current.id, text: text)
        queue.rows.setText(text, for: current.id)
        queue.moveToFront(current.id)
        if let next {
            moveTo(next.id, explicit: true)
        } else {
            currentText = text
        }
    }

    /// Deletes the selected recording from disk and selects the next one in the list, else the last one.
    /// Throws on failure, leaving the selection unchanged.
    public func delete() throws {
        guard let current else { return }
        let next = queue.next(after: current.id)
        try dataset.delete(id: current.id)
        queue.remove(current.id)
        moveTo((next ?? queue.recordings.last)?.id, explicit: true)
    }

    private func keepOrSelectFirst() {
        if queue.recording(id: selectedID) != nil { return }
        moveTo(queue.recordings.first?.id, explicit: false)
    }

    private func moveTo(_ id: String?, explicit: Bool) {
        queue.requestAutoplay(explicit && id != nil && id != selectedID)
        selectedID = id
        currentText = current?.readTranscription() ?? ""
    }
}
