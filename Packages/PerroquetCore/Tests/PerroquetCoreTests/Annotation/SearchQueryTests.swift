import XCTest
@testable import PerroquetCore

final class SearchQueryTests: XCTestCase {
    private func found(_ query: SearchQuery, in string: String) -> [String] {
        query.matches(in: string).map { String(string[$0]) }
    }

    func testIgnoresCaseByDefault() {
        XCTAssertEqual(found(SearchQuery("paris"), in: "Paris et PARIS"), ["Paris", "PARIS"])
    }

    func testMatchCase() {
        XCTAssertEqual(found(SearchQuery("Paris", matchesCase: true), in: "Paris et PARIS"), ["Paris"])
        XCTAssertFalse(SearchQuery("paris", matchesCase: true).isFound(in: "Paris"))
    }

    func testMatchWholeWord() {
        let query = SearchQuery("chat", matchesWholeWord: true)
        XCTAssertEqual(found(query, in: "chaton, le chat, l'chat_x chat2 Chat."), ["chat", "Chat"])
        XCTAssertFalse(query.isFound(in: "chaton"))
        XCTAssertTrue(query.isFound(in: "un chaton et un chat"))
    }

    func testWholeWordChecksOnlyWordEdges() {
        let query = SearchQuery("l'", matchesWholeWord: true)
        XCTAssertEqual(found(query, in: "l'homme, al'"), ["l'"])
    }

    func testBothOptions() {
        let query = SearchQuery("Chat", matchesCase: true, matchesWholeWord: true)
        XCTAssertEqual(found(query, in: "Chaton chat Chat"), ["Chat"])
    }

    func testBlankFindsEverythingAndMarksNothing() {
        XCTAssertTrue(SearchQuery("  ").isFound(in: "rien"))
        XCTAssertTrue(SearchQuery("  ").matches(in: "a  b").isEmpty)
    }
}
