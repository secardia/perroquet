import Foundation

/// The ids of one status folder in list order (see `DatasetStore.ids(in:)`), of which only a growing prefix is
/// resolved into recordings.
struct RecordingPage {
    /// Number of recordings resolved per page.
    static let defaultSize = 50

    /// Every id of the folder, in list order; the source of the counts.
    private(set) var ids: [String] = []
    /// Resolved recordings of the loaded prefix, in list order; ids without audio are skipped.
    private(set) var recordings: [DatasetRecording] = []

    private let dataset: DatasetStore
    private let status: RecordingStatus
    private let size: Int
    private var consumed = 0

    /// An empty page over the `status` folder of `dataset`, `size` recordings at a time.
    init(dataset: DatasetStore, status: RecordingStatus, size: Int = RecordingPage.defaultSize) {
        self.dataset = dataset
        self.status = status
        self.size = size
    }

    /// Whether ids remain beyond the loaded prefix.
    var hasMore: Bool { consumed < ids.count }

    /// Replaces the ids and reloads the prefix: at least one page, everything already loaded, and up to `keeping`.
    mutating func reset(ids newIDs: [String], keeping id: String?) {
        let known = Dictionary(recordings.map { ($0.id, $0) }) { first, _ in first }
        let wanted = max(size, consumed, id.flatMap { newIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        ids = newIDs
        recordings = []
        consumed = 0
        load(upTo: wanted, known: known)
    }

    /// Resolves the next page.
    mutating func loadMore() {
        load(upTo: consumed + size, known: [:])
    }

    /// Drops a recording, wherever it is.
    mutating func remove(_ id: String) {
        if let index = ids.firstIndex(of: id) {
            if index < consumed { consumed -= 1 }
            ids.remove(at: index)
        }
        recordings.removeAll { $0.id == id }
    }

    /// Moves a listed recording to the top of the list, resolving it when it was beyond the loaded prefix.
    mutating func moveToFront(_ id: String) {
        guard let index = ids.firstIndex(of: id) else { return }
        let recording = recordings.firstIndex { $0.id == id }.map { recordings.remove(at: $0) }
            ?? (index < consumed ? nil : dataset.recording(id: id, status: status))
        if index >= consumed { consumed += 1 }
        ids.remove(at: index)
        ids.insert(id, at: 0)
        if let recording { recordings.insert(recording, at: 0) }
    }

    /// The recording listed right after `id`, loading further pages when needed; nil when `id` is not listed or last.
    mutating func next(after id: String) -> DatasetRecording? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        let following = Set(ids[(index + 1)...])
        while true {
            if let found = recordings.first(where: { following.contains($0.id) }) { return found }
            guard hasMore else { return nil }
            loadMore()
        }
    }

    private mutating func load(upTo limit: Int, known: [String: DatasetRecording]) {
        let end = min(limit, ids.count)
        guard consumed < end else { return }
        for id in ids[consumed..<end] {
            if let recording = known[id] ?? dataset.recording(id: id, status: status) {
                recordings.append(recording)
            }
        }
        consumed = end
    }
}
