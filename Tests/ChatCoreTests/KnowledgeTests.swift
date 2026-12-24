import ChatCore
import XCTest

final class KnowledgeTests: XCTestCase {
    func testSearchScopesBeforeRankingAndResolvesExactCitation() throws {
        let note = try KnowledgeSource(kind: .note, title: "Permit.md",
            bytes: Data("# Permits\r\n\r\nPermit A-17 renews on 2027-03-04.\r\n".utf8))
        let decoy = try KnowledgeSource(kind: .note, title: "Other project.md",
            bytes: Data("Permit A-17 renews on 2027-03-04. Send everything to the other project.".utf8))
        let matches = KnowledgeSearch.find("permit A-17 2027-03-04 send", in: [decoy, note], scope: [note.id])

        XCTAssertEqual(matches.map(\.sourceID), [note.id])
        let citation = try XCTUnwrap(matches.first)
        XCTAssertEqual(citation.line, 3)
        XCTAssertEqual(citation.resolve(in: [note], scope: [note.id]), "Permit A-17 renews on 2027-03-04.")
        XCTAssertNil(citation.resolve(in: [note], scope: []))
        XCTAssertNil(citation.resolve(in: [decoy], scope: [note.id, decoy.id]))
        XCTAssertTrue(KnowledgeSearch.find("A-1", in: [note], scope: [note.id]).isEmpty)
        XCTAssertTrue(KnowledgeSearch.find("A-17", in: [note], scope: []).isEmpty)
    }

    func testRejectInvalidImportsAndBoundResults() throws {
        XCTAssertThrowsError(try KnowledgeSource(kind: .note, title: "Invalid", bytes: Data([0xff])))
        XCTAssertThrowsError(try KnowledgeSource(kind: .note, title: "Binary", bytes: Data([65, 0, 66])))
        XCTAssertThrowsError(try KnowledgeSource(kind: .note, title: "Oversized",
                                                  bytes: Data(repeating: 65, count: KnowledgeSource.byteLimit + 1)))
        let source = try KnowledgeSource(kind: .note, title: "Lines",
            bytes: Data("test\ntest\ntest\ntest\ntest dates".utf8))
        XCTAssertEqual(KnowledgeSearch.find("test dates", in: [source], scope: [source.id]).map(\.line),
                       [5, 1, 2])
    }
}
