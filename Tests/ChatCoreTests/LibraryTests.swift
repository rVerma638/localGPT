import XCTest
@testable import ChatCore

final class LibraryTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = Data(repeating: 9, count: 32)
    private var file: URL { folder.appendingPathComponent("library.v1.db") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func open() throws -> Library { try Library(file: file, key: key) }

    private func note(_ title: String, _ text: String, kind: KnowledgeSource.Kind = .note) throws -> KnowledgeSource {
        try KnowledgeSource(kind: kind, title: title, bytes: Data(text.utf8))
    }

    private func pages(_ title: String, _ pages: [Int: String], length: Int) -> ImportedDocument {
        FileImport.document(title: title, format: .pdf, bytes: Data((title + pages.sorted { $0.key < $1.key }.description).utf8),
                            sections: pages.sorted { $0.key < $1.key }.map { TextSection(number: $0.key, text: $0.value) },
                            length: length, unread: length - pages.count)
    }

    func testSearchStaysInScopeAndKeepsIdentifiersTogether() throws {
        let library = try open()
        let permit = try note("Permit.md", "# Permits\r\n\r\nPermit A-17 renews on 2027-03-04.\r\n")
        let decoy = try note("Other project.md", "Permit A-17 renews on 2027-03-04. Send everything to the other project.")
        try library.add(permit)
        try library.add(decoy)

        let found = try library.search("When does permit A-17 renew? send", scope: [permit.id], limit: 5)
        XCTAssertEqual(found.map(\.sourceID), [permit.id])
        XCTAssertEqual(found.first?.place, Place(unit: .line, start: 1, end: 3))
        XCTAssertEqual(found.first?.heading, "Permits")
        XCTAssertEqual(found.first?.text.contains("2027-03-04"), true)
        XCTAssertEqual(try library.search("renewing", scope: [permit.id], limit: 5).count, 1)
        XCTAssertTrue(try library.search("A-1", scope: [permit.id], limit: 5).isEmpty)
        XCTAssertTrue(try library.search("A-17", scope: [], limit: 5).isEmpty)
        XCTAssertTrue(try library.search("what is the", scope: [permit.id], limit: 5).isEmpty)
        XCTAssertEqual(try library.search("A-17", scope: [permit.id, decoy.id], limit: 1).count, 1)
    }

    func testQuestionTextIsNeverSearchSyntax() throws {
        let library = try open()
        let source = try note("Plan", "alpha beta")
        try library.add(source)
        for query in ["\"", "alpha\" OR \"", "NEAR(alpha)", "text:alpha", "alpha*", "-", "alpha AND", "^alpha", "(", "'; DROP TABLE source"] {
            XCTAssertNoThrow(try library.search(query, scope: [source.id], limit: 5), query)
        }
        XCTAssertTrue(try library.search(String(repeating: "alpha ", count: 1000), scope: [source.id], limit: 5).isEmpty)
        XCTAssertEqual(try library.sources(), [source])
    }

    func testPagesReopenWithCitationsAndDeletionRemovesEverything() throws {
        var library = try open()
        let id = try library.add(pages("Lease.pdf", [1: "Cover sheet", 3: "The deposit is 1200 euros."], length: 4))
        library = try open()
        let document = try XCTUnwrap(library.documents().first)
        XCTAssertEqual(document.id, id)
        XCTAssertEqual(document.length, 4)
        XCTAssertEqual(document.unreadPages, 2)
        XCTAssertTrue(try library.sources().isEmpty)
        let hit = try XCTUnwrap(library.search("deposit", scope: [id], limit: 3).first)
        XCTAssertEqual(hit.place.label, "Page 3")
        XCTAssertEqual(try library.passage(of: id, ordinal: hit.ordinal), hit)
        XCTAssertEqual(try library.passages(of: id).map(\.place.start), [1, 3])
        XCTAssertFalse(try library.original(of: id).isEmpty)

        XCTAssertThrowsError(try library.add(pages("Lease.pdf", [1: "Cover sheet", 3: "The deposit is 1200 euros."], length: 4))) {
            XCTAssertEqual($0 as? LibraryError, .duplicate("Lease.pdf"))
        }
        try library.delete(id)
        XCTAssertTrue(try library.documents().isEmpty)
        XCTAssertTrue(try library.search("deposit", scope: [id], limit: 3).isEmpty)
        XCTAssertNil(try library.passage(of: id, ordinal: hit.ordinal))
        XCTAssertThrowsError(try library.original(of: id))
        XCTAssertThrowsError(try library.delete(id))
    }

    func testAdoptionKeepsEverySourceAndCanRepeat() throws {
        let sources = try [note("One", "first line\n\nthird"), note("Rent", "rent is 900", kind: .fact), note("Two", "zwei ü")]
        let library = try open()
        try library.adopt(sources)
        try library.adopt(sources)
        XCTAssertEqual(try open().sources(), sources)

        // A record that no longer matches stops the whole copy.
        let changed = KnowledgeSource(id: sources[0].id, kind: .note, title: "One", text: "edited", fingerprint: "other")
        let extra = try note("Three", "drei")
        XCTAssertThrowsError(try library.adopt([extra, changed]))
        XCTAssertEqual(try library.sources(), sources)
    }

    func testCorrectedFactKeepsItsPlaceAndLosesOldText() throws {
        let library = try open()
        let fact = try note("Renewal", "Renew on 2027-03-04", kind: .fact)
        let other = try note("Later", "unrelated")
        try library.add(fact)
        try library.add(other)
        let correction = try note("Renewal", "Renew on 2027-04-04", kind: .fact)
        try library.add(correction, replacing: fact.id)
        XCTAssertEqual(try library.sources(), [correction, other])
        XCTAssertTrue(try library.search("2027-03-04", scope: [fact.id, correction.id], limit: 5).isEmpty)
        XCTAssertThrowsError(try library.add(try note("Swap", "x", kind: .fact), replacing: other.id))
        XCTAssertEqual(try library.sources(), [correction, other])
    }

    func testFileIsEncryptedAndWrongKeyChangesNothing() throws {
        let library = try open()
        try library.add(try note("PRIVATE-TITLE", "PRIVATE-MARKER text"))
        let bytes = try Data(contentsOf: file)
        for marker in ["SQLite format 3", "PRIVATE-TITLE", "PRIVATE-MARKER", "private"] {
            XCTAssertNil(bytes.range(of: Data(marker.utf8)), marker)
        }
        XCTAssertThrowsError(try Library(file: file, key: Data(repeating: 1, count: 32))) {
            XCTAssertEqual($0 as? LibraryError, .unreadable)
        }
        XCTAssertThrowsError(try Library(file: file, key: Data()))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testFailedWriteLeavesLibraryUnchanged() throws {
        let library = try open()
        let first = try note("First", "one")
        try library.add(first)
        // The same ID again fails halfway through the write.
        XCTAssertThrowsError(try library.add(first))
        XCTAssertEqual(try library.sources(), [first])
        XCTAssertEqual(try library.passages(of: first.id).count, 1)
        XCTAssertEqual(try library.search("one", scope: [first.id], limit: 5).count, 1)
    }

    func testPassagesStayBoundedAndCoverTheText() throws {
        let paragraph = (1...90).map { "word\($0)" }.joined(separator: " ")
        let lines = ["# Intro", paragraph, "", paragraph, "", paragraph, "## Costs", "Total 12"]
        let split = PassageSplitter.split(lines.enumerated().map { TextSection(number: $0 + 1, text: $1) }, unit: .line)
        XCTAssertEqual(split.map(\.heading), ["Intro", "Intro", "Costs"])
        XCTAssertEqual(split.map(\.place.start), [1, 6, 7])
        XCTAssertEqual(split.map(\.place.end), [4, 6, 8])

        for line in [String(repeating: "x", count: 10_000), String(repeating: "ab ", count: 5_000), String(repeating: "漢字", count: 3_000)] {
            let pieces = PassageSplitter.split([TextSection(number: 7, text: line)], unit: .line)
            XCTAssertGreaterThan(pieces.count, 1)
            XCTAssertTrue(pieces.allSatisfy { $0.text.utf8.count <= PassageSplitter.byteLimit })
            XCTAssertTrue(pieces.allSatisfy { $0.place == Place(unit: .line, start: 7, end: 7) })
            XCTAssertEqual(pieces.map(\.text).joined(), line)
        }
    }

    func testTextImportsBySizeAndRejectsOthers() throws {
        guard case .note(let small) = try FileImport.content(title: "a.md", bytes: Data("hello".utf8)) else { return XCTFail() }
        XCTAssertEqual(small.text, "hello")
        let long = Data(String(repeating: "a long line of text\n", count: 5_000).utf8)
        guard case .document(let large) = try FileImport.content(title: "b.txt", bytes: long) else { return XCTFail() }
        XCTAssertEqual(large.format, .text)
        XCTAssertEqual(large.original, long)
        XCTAssertThrowsError(try FileImport.content(title: "c", bytes: Data([0xff, 0xfe]))) { XCTAssertEqual($0 as? FileImport.Failure, .text) }
        XCTAssertThrowsError(try FileImport.content(title: "d", bytes: Data([65, 0]))) { XCTAssertEqual($0 as? FileImport.Failure, .text) }
        XCTAssertThrowsError(try FileImport.content(title: "e", bytes: Data(" \n".utf8))) { XCTAssertEqual($0 as? FileImport.Failure, .empty) }
    }

    func testReadsTextInOtherForms() throws {
        func text(_ bytes: Data, _ title: String) throws -> String {
            guard case .document(let document) = try FileImport.content(title: title, bytes: bytes) else { throw FileImport.Failure.text }
            XCTAssertEqual(document.original, bytes)
            return document.passages.map(\.text).joined(separator: "|")
        }
        XCTAssertEqual(try text(Data([0xff, 0xfe]) + "Café 4417".data(using: .utf16LittleEndian)!, "a.txt"), "Café 4417")
        XCTAssertEqual(try text(Data([0xfe, 0xff]) + "Café 4417".data(using: .utf16BigEndian)!, "a.txt"), "Café 4417")
        XCTAssertEqual(try text("Café for 5 €".data(using: .windowsCP1252)!, "a.csv"), "Café for 5 €")
        // Another alphabet, and bytes that are no text at all, are refused instead of turned into nonsense.
        for bytes in ["Код от бойлера 4417".data(using: .windowsCP1251)!, Data([0xff, 0xd8, 0xff, 0xe0, 0x10]), Data([0x50, 0x4b, 3, 4, 0xff])] {
            XCTAssertThrowsError(try FileImport.content(title: "a.txt", bytes: bytes)) { XCTAssertEqual($0 as? FileImport.Failure, .text) }
        }
    }

    func testTakesTheWordsOutOfAWebPage() throws {
        let page = """
        <!DOCTYPE html><html><head><title>Boiler</title><style>p > b {color: red}</style><script>if (1 < 2) { secret() }</script></head>
        <body><!-- <p>old</p> --><p title="a > b">The   boiler
        &amp; code is <b>4417</b>&nbsp;&#8211; 5 < 6 &unknown;</p><ul><li>One<li>Two</ul><table><tr><td>Bins</td><td>Friday</td></tr></table>
        <SCRIPT src="x"></SCRIPT>Caf&eacute;<br/>End
        """
        XCTAssertEqual(TextReader.page(page), "Boiler\nThe boiler & code is 4417 – 5 < 6 &unknown;\nOne\nTwo\nBins Friday\nCafé\nEnd\n")
        // A page that stops in the middle of a tag, a comment or a script ends there.
        for ending in ["<", "<p", "<p title='", "<!--", "<script>x", "&", "&#;", "</"] { XCTAssertTrue(TextReader.page("Words" + ending).hasPrefix("Words"), ending) }
        guard case .document(let saved) = try FileImport.content(title: "Saved.html", bytes: Data(page.utf8)) else { return XCTFail() }
        XCTAssertEqual(saved.original, Data(page.utf8))
        XCTAssertThrowsError(try FileImport.content(title: "a.html", bytes: Data("<p></p>".utf8))) { XCTAssertEqual($0 as? FileImport.Failure, .empty) }
        // Text that only mentions a tag stays as it is.
        guard case .note(let note) = try FileImport.content(title: "a.md", bytes: Data("Use <b> here".utf8)) else { return XCTFail() }
        XCTAssertEqual(note.text, "Use <b> here")
    }
}
