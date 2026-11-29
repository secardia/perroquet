import XCTest
@testable import PerroquetCore

final class LocalModelTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "ara-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testNoEncoderMeansNoLocalModel() {
        XCTAssertNil(Transcriber.localModelIdentifier(in: directory))
    }

    func testIdentifierComesFromModelIdFile() throws {
        try FileManager.default.createDirectory(at: directory.appending(path: "Encoder.mlmodelc"), withIntermediateDirectories: true)
        try "perroquet/ara-1\n".write(to: directory.appending(path: "model_id.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Transcriber.localModelIdentifier(in: directory), "perroquet/ara-1")
    }

    func testIdentifierFallsBackToFolderName() throws {
        try FileManager.default.createDirectory(at: directory.appending(path: "Encoder.mlmodelc"), withIntermediateDirectories: true)
        XCTAssertEqual(Transcriber.localModelIdentifier(in: directory), "local/\(directory.lastPathComponent)")
    }
}
