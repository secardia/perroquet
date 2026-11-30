import Foundation
import Observation

/// Shared machinery of a list of recordings of one status: paging, lazy row details, guarded reload,
/// text search, navigation and the autoplay request.
///
/// The list shows the listed ids whose transcription contains the search text, or all of them with no search.
@MainActor
@Observable
final class RecordingQueue {
    /// Loaded recordings shown by the search, in list order.
    var recordings: [DatasetRecording] { page.recordings }
    /// Number of recordings of the status, from the folder listing, whatever the search.
    var count: Int { listed.count }
    /// Whether more recordings can be loaded into the list.
    var hasMore: Bool { page.hasMore }
    /// Lazily read row details.
    let rows = RecordingRows()
    /// Text of the search field, as typed. Lives here rather than in the page so it stays in step with the
    /// filtered list when the page is left and opened again; `search` applies it.
    var searchText = ""

    private var page: RecordingPage
    /// Every id of the status folder, in list order.
    private var listed: [String] = []
    /// Text searched in the transcriptions, ignoring case; empty shows every recording.
    @ObservationIgnored private var query = ""
    @ObservationIgnored private let dataset: DatasetStore
    @ObservationIgnored private let status: RecordingStatus
    @ObservationIgnored private let scan: @Sendable (DatasetStore) async -> [String]
    @ObservationIgnored private var lastSignature: [Date?]?
    @ObservationIgnored private var autoplayRequested = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var searchGeneration = 0

    /// Starts empty: the first `reload` lists the folder. `scan` lists the ids of `status` in list order.
    init(
        dataset: DatasetStore,
        status: RecordingStatus,
        pageSize: Int,
        scan: (@Sendable (DatasetStore) async -> [String])? = nil
    ) {
        self.dataset = dataset
        self.status = status
        self.scan = scan ?? { await RecordingQueue.scanOffMain($0, status: status) }
        page = RecordingPage(dataset: dataset, status: status, size: pageSize)
    }

    /// Lists the ids of `status` in list order on a background task.
    nonisolated static func scanOffMain(_ dataset: DatasetStore, status: RecordingStatus) async -> [String] {
        await Task.detached { dataset.ids(in: status) }.value
    }

    /// The ids among `ids` whose transcription contains `query`, ignoring case, in the same order; all of them
    /// when `query` is empty. Transcriptions are read on a background task.
    nonisolated static func matching(
        _ query: String, in ids: [String], dataset: DatasetStore, status: RecordingStatus
    ) async -> [String] {
        if query.isEmpty { return ids }
        return await Task.detached {
            ids.filter {
                dataset.recording(id: $0, status: status)?.readTranscription()
                    .range(of: query, options: .caseInsensitive) != nil
            }
        }.value
    }

    /// Re-reads the dataset off the main actor; does nothing when the folders did not change or when a mutation
    /// happened during the scan. Reloads the page of the current search up to `keeping`, then calls `apply` with the
    /// listed ids and the ids listed before.
    func reload(keeping: () -> String?, apply: (_ listed: [String], _ known: Set<String>) -> Void) async {
        let signature = dataset.signature()
        guard signature != lastSignature else { return }
        let startedAt = generation
        let listed = await scan(dataset)
        var searched: String
        var shown: [String]
        repeat {
            searched = query
            shown = await Self.matching(searched, in: listed, dataset: dataset, status: status)
        } while searched != query
        guard generation == startedAt else { return }
        lastSignature = signature
        let known = Set(self.listed)
        self.listed = listed
        searchGeneration += 1
        page.reset(ids: shown, keeping: keeping())
        rows.keep(Set(listed))
        apply(listed, known)
    }

    /// Shows only the recordings whose transcription contains `text`, ignoring case; all of them when `text` is
    /// blank. A newer search or reload supersedes this one. Reloads the page up to `keeping`.
    func search(_ text: String, keeping: () -> String?) async {
        searchText = text
        query = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
        searchGeneration += 1
        let startedAt = searchGeneration
        let matches = Set(await Self.matching(query, in: listed, dataset: dataset, status: status))
        guard searchGeneration == startedAt else { return }
        page.reset(ids: listed.filter(matches.contains), keeping: keeping())
    }

    /// Loads the next page.
    func loadMore() {
        page.loadMore()
    }

    /// The recording listed right after `id`, loading further pages when needed.
    func next(after id: String) -> DatasetRecording? {
        page.next(after: id)
    }

    /// The loaded recording `id`, if any.
    func recording(id: String?) -> DatasetRecording? {
        recordings.first { $0.id == id }
    }

    /// Drops a recording from the list after it left the status folder.
    func remove(_ id: String) {
        listed.removeAll { $0 == id }
        page.remove(id)
        rows.remove(id)
        generation += 1
    }

    /// Moves a recording to the top of the list after it was validated again, which cancels any reload scan
    /// in flight.
    func moveToFront(_ id: String) {
        if let index = listed.firstIndex(of: id) { listed.insert(listed.remove(at: index), at: 0) }
        page.moveToFront(id)
        generation += 1
    }

    /// Asks the editor to autoplay the recording just reached, when `requested`.
    func requestAutoplay(_ requested: Bool) {
        autoplayRequested = requested
    }

    /// Returns whether an autoplay was requested, then clears the request.
    func takeAutoplayRequest() -> Bool {
        defer { autoplayRequested = false }
        return autoplayRequested
    }
}
