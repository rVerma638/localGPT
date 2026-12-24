import XCTest
@testable import ChatCore

final class EvidenceTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var library: Library!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = try Library(file: folder.appendingPathComponent("library.v1.db"), key: Data(repeating: 3, count: 32))
    }

    override func tearDownWithError() throws {
        library = nil
        try FileManager.default.removeItem(at: folder)
    }

    private func add(_ title: String, _ pages: [String]) throws -> UUID {
        try library.add(FileImport.document(title: title, format: .pdf, bytes: Data((title + pages.joined()).utf8),
            sections: pages.enumerated().map { TextSection(number: $0 + 1, text: $1) }, length: pages.count, unread: 0))
    }

    private func gather(_ question: String, _ scope: Set<UUID>, _ history: [Message] = [], limit: Int = 32_000) throws -> Evidence? {
        try Evidence.gather(for: question, in: library, scope: scope, history: history, byteLimit: limit)
    }

    func testReadsCitationMarkers() {
        XCTAssertEqual(Citations.numbers(in: "Yes [S2]. Also [S1, S12] and [S2; S3]."), [2, 1, 12, 3])
        XCTAssertEqual(Citations.numbers(in: "S1 (S2) [1] [Sx] [S] [S99999999999]"), [])
    }

    func testFollowUpKeepsNumbersAndCitedPassages() throws {
        let lease = try add("Lease.pdf", ["Rent is 900 euros.", "The deposit is 1200 euros.", "Pets are allowed."])
        let decoy = try add("Decoy.pdf", ["The deposit is SECRET."])
        let first = try XCTUnwrap(gather("What is the deposit?", [lease]))
        XCTAssertEqual(first.references.map(\.place.label), ["Page 2"])
        XCTAssertEqual(first.references.map(\.number), [1])
        XCTAssertFalse(first.prompt.contains("SECRET"))
        XCTAssertTrue(first.prompt.hasSuffix("What is the deposit?"))

        var chat = Conversation(mode: .nvidia, model: "m", workspace: .library([lease]))
        chat.checkpoint("What is the deposit?", references: first.references)
        chat.completeCheckpoint(reply: "1200 euros [S1]. Also [S7].")
        XCTAssertEqual(chat.messages.map(\.references?.count), [nil, 1])
        XCTAssertEqual(chat.messages.last?.unmatchedCitations, [7])

        let next = try XCTUnwrap(gather("And pets?", [lease], chat.completedMessages))
        XCTAssertEqual(next.references.map(\.number), [1, 2])
        XCTAssertEqual(next.references.map(\.place.start), [2, 3])
        XCTAssertNotNil(try gather("Say that more briefly", [lease], chat.completedMessages))
        _ = decoy
    }

    func testNoMatchSendsNothingUnlessOneFileIsOpen() throws {
        let one = try add("One.pdf", ["Alpha", "Beta"])
        let two = try add("Two.pdf", ["Gamma"])
        XCTAssertNil(try gather("zebra", [one, two]))
        let opening = try XCTUnwrap(gather("Summarize", [one]))
        XCTAssertEqual(opening.references.map(\.place.start), [1, 2])
        XCTAssertTrue(opening.prompt.contains("opening passages"))
    }

    func testPromptStaysWithinLimitAndEscapesFileText() throws {
        let page = String(repeating: "deposit \"quoted\" \\ text\n", count: 80)
        let id = try add("Big \"file\".pdf", (0..<20).map { "\($0) " + page })
        for limit in [6_000, 32_000] {
            let evidence = try XCTUnwrap(gather("deposit", [id], limit: limit))
            XCTAssertLessThanOrEqual(evidence.prompt.utf8.count, limit)
            let start = try XCTUnwrap(evidence.prompt.range(of: "\n[")).upperBound
            let end = try XCTUnwrap(evidence.prompt.range(of: "]\nUser question", options: .backwards)).lowerBound
            let json = "[" + evidence.prompt[start..<end] + "]"
            let items = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]])
            XCTAssertEqual(items.map { $0["marker"] }, evidence.references.map(\.marker))
        }
        XCTAssertNil(try gather("deposit", [id], limit: 500))
    }

    func testMessagesSavedBeforeReferencesStillOpen() throws {
        let old = Data(#"{"id":"6B0E3E0A-52C5-4C61-9B0C-3C54B1B7F5A1","role":"user","text":"Hi"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Message.self, from: old).references)
    }
}
