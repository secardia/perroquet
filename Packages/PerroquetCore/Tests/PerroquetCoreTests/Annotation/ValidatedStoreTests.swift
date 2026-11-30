import XCTest
@testable import PerroquetCore

@MainActor
final class ValidatedStoreTests: XCTestCase {
    private var root: URL!
    private var dataset: DatasetStore!
    private var clock: TimeInterval = 0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ValidatedTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        dataset = DatasetStore(root: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Adds a recording and validates it one second after the previous validation.
    private func addValidated(_ id: String, text: String = "text") throws {
        try dataset.addPending(
            samples: [0],
            transcription: TranscriptionRecord(
                text: "raw \(id)", duration: 1, modelIdentifier: "m"),
            id: id)
        clock += 1
        try dataset.validate(id: id, text: text, date: Date(timeIntervalSinceReferenceDate: clock))
    }

    private func loadedStore(pageSize: Int = RecordingPage.defaultSize) async -> ValidatedStore {
        let store = ValidatedStore(dataset: dataset, pageSize: pageSize)
        await store.reload()
        return store
    }

    func testOpensOnNewestValidatedOnly() async throws {
        try addValidated("a")
        try addValidated("b")
        try dataset.addPending(
            samples: [0],
            transcription: TranscriptionRecord(
                text: "p", duration: 1, modelIdentifier: "m"),
            id: "c")
        let store = await loadedStore()
        XCTAssertEqual(store.recordings.map(\.id), ["b", "a"])
        XCTAssertEqual(store.selectedID, "b")
        XCTAssertEqual(store.validatedCount, 2)
        XCTAssertFalse(store.takeAutoplayRequest())
    }

    func testListsByValidationOrderAndSavesTowardsEarlierValidations() async throws {
        try addValidated("b", text: "tb")
        try addValidated("c", text: "tc")
        try addValidated("a", text: "ta")
        let store = await loadedStore()
        XCTAssertEqual(store.recordings.map(\.id), ["a", "c", "b"])
        XCTAssertEqual(store.selectedID, "a")
        try store.save("fixed")
        XCTAssertEqual(store.selectedID, "c")
        try store.delete()
        XCTAssertEqual(store.selectedID, "b")
    }

    func testSaveRevalidatesNowMovesToTheTopAndSelectsTheFollowingOne() async throws {
        try addValidated("a", text: "ta")
        try addValidated("b", text: "tb")
        try addValidated("c", text: "tc")
        let store = await loadedStore()
        store.select("b")
        try store.save("tb corrigé")

        XCTAssertEqual(store.recordings.map(\.id), ["b", "c", "a"])
        XCTAssertEqual(store.selectedID, "a")
        XCTAssertEqual(store.rows.texts["b"], "tb corrigé")
        XCTAssertEqual(dataset.ids(in: .validated), ["b", "c", "a"])
        XCTAssertEqual(dataset.recording(id: "b", status: .validated)?.readTranscription(), "tb corrigé")
        let reloaded = await loadedStore()
        XCTAssertEqual(reloaded.recordings.map(\.id), ["b", "c", "a"])
    }

    func testSavingTheLastOneMovesItToTheTopAndKeepsItSelected() async throws {
        try addValidated("a")
        try addValidated("b")
        let store = await loadedStore()
        store.select("a")
        try store.save("fixed")
        XCTAssertEqual(store.recordings.map(\.id), ["a", "b"])
        XCTAssertEqual(store.selectedID, "a")
        XCTAssertEqual(store.currentText, "fixed")
    }

    func testSaveBeyondTheFirstPageKeepsThePageConsistent() async throws {
        for index in 0..<4 { try addValidated("r\(index)") }
        let store = await loadedStore(pageSize: 2)
        store.loadMore()
        store.select("r1")
        try store.save("fixed")
        XCTAssertEqual(store.recordings.map(\.id), ["r1", "r3", "r2", "r0"])
        XCTAssertEqual(store.selectedID, "r0")
        XCTAssertFalse(store.hasMore)
    }

    func testSearchFiltersAndKeepsTheSelectionWhenItMatches() async throws {
        try addValidated("a", text: "bonjour Paris")
        try addValidated("b", text: "au revoir")
        try addValidated("c", text: "Paris la nuit")
        let store = await loadedStore()
        store.select("a")
        await store.search("paris")
        XCTAssertEqual(store.recordings.map(\.id), ["c", "a"])
        XCTAssertEqual(store.searchText, "paris")
        XCTAssertEqual(store.selectedID, "a")
        await store.search("revoir")
        XCTAssertEqual(store.selectedID, "b")
        XCTAssertEqual(store.validatedCount, 3)
        await store.search("")
        XCTAssertEqual(store.recordings.map(\.id), ["c", "b", "a"])
        XCTAssertEqual(store.selectedID, "b")
    }

    func testEmptyDataset() async {
        let store = await loadedStore()
        XCTAssertNil(store.selectedID)
        XCTAssertNil(store.current)
        XCTAssertEqual(store.validatedCount, 0)
    }

    func testRowTextIsReadLazilyAndCached() async throws {
        try addValidated("a", text: "hello")
        let store = await loadedStore()
        XCTAssertTrue(store.rows.texts.isEmpty)
        let recording = try XCTUnwrap(store.recordings.first)
        await store.rows.load(recording)
        XCTAssertEqual(store.rows.texts["a"], "hello")
    }

    func testSelectChangesTextAndRequestsAutoplay() async throws {
        try addValidated("a", text: "ta")
        try addValidated("b", text: "tb")
        let store = await loadedStore()
        XCTAssertEqual(store.currentText, "tb")
        store.select("a")
        XCTAssertEqual(store.currentText, "ta")
        XCTAssertTrue(store.takeAutoplayRequest())
        store.select("a")
        XCTAssertFalse(store.takeAutoplayRequest())
    }

    func testSaveRewritesTextKeepsValidatedAndSelectsTheFollowingOne() async throws {
        try addValidated("a", text: "ta")
        try addValidated("b", text: "tb")
        let store = await loadedStore()
        try store.save("fixed")
        XCTAssertEqual(store.selectedID, "a")
        XCTAssertEqual(store.rows.texts["b"], "fixed")
        XCTAssertEqual(store.validatedCount, 2)
        let saved = try XCTUnwrap(dataset.recording(id: "b", status: .validated))
        XCTAssertEqual(saved.readTranscription(), "fixed")
    }

    func testSaveOnOldestStaysSelected() async throws {
        try addValidated("a")
        let store = await loadedStore()
        try store.save("fixed")
        XCTAssertEqual(store.selectedID, "a")
        XCTAssertEqual(store.currentText, "fixed")
    }

    func testDeleteSelectsNextOlderThenNewerThenNone() async throws {
        try addValidated("a")
        try addValidated("b")
        try addValidated("c")
        let store = await loadedStore()
        store.select("b")
        try store.delete()
        XCTAssertEqual(store.selectedID, "a")
        XCTAssertEqual(dataset.ids(in: .validated), ["c", "a"])
        try store.delete()
        XCTAssertEqual(store.selectedID, "c")
        try store.delete()
        XCTAssertNil(store.selectedID)
        XCTAssertEqual(store.validatedCount, 0)
    }

    func testReloadPicksUpNewValidationAndKeepsSelection() async throws {
        try addValidated("a")
        let store = await loadedStore()
        try addValidated("b")
        await store.reload()
        XCTAssertEqual(store.recordings.map(\.id), ["b", "a"])
        XCTAssertEqual(store.selectedID, "a")
    }

    func testFirstPageCountAndLoadMore() async throws {
        for index in 0..<5 { try addValidated("r\(index)") }
        let store = await loadedStore(pageSize: 2)
        XCTAssertEqual(store.recordings.map(\.id), ["r4", "r3"])
        XCTAssertEqual(store.validatedCount, 5)
        store.loadMore()
        XCTAssertEqual(store.recordings.map(\.id), ["r4", "r3", "r2", "r1"])
        XCTAssertTrue(store.hasMore)
    }

    func testDeleteCrossesThePageBoundary() async throws {
        for index in 0..<4 { try addValidated("r\(index)") }
        let store = await loadedStore(pageSize: 2)
        XCTAssertEqual(store.recordings.count, 2)
        store.select("r2")
        try store.delete()
        XCTAssertEqual(store.selectedID, "r1")
        XCTAssertEqual(store.recordings.count, 3)
        XCTAssertEqual(store.validatedCount, 3)
    }
}
