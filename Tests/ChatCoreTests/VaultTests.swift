import XCTest
@testable import ChatCore

private final class TestSecrets: VaultSecrets {
    var values: [String: Data] = [:]
    func read(_ account: String) throws -> Data? { values[account] }
    func add(_ data: Data, for account: String) throws {
        XCTAssertNil(values[account])
        values[account] = data
    }
    func replace(_ data: Data?, for account: String) throws { values[account] = data }
}

final class VaultTests: XCTestCase {
    private let secrets = TestSecrets()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let note = Data("synthetic encrypted transcript marker".utf8)
    private var file: URL { folder.appendingPathComponent("history.v1.enc") }

    private func open() throws -> Vault { try Vault(folder: folder, secrets: secrets) }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testNvidiaImportIsSeparateAndCannotOverwrite() throws {
        let vault = try open()
        let fixture = "nvapi-" + String(repeating: "x", count: 25)
        try vault.setAPIKey("openai-fixture")
        try vault.importNvidiaKey(fixture)
        try vault.importNvidiaKey(fixture)
        XCTAssertThrowsError(try vault.importNvidiaKey(fixture + "y"))
        XCTAssertThrowsError(try vault.setAPIKey(fixture))
        XCTAssertEqual(try vault.nvidiaKey(), fixture)
        try vault.setNvidiaKey(nil)
        XCTAssertNil(try vault.nvidiaKey())
        XCTAssertEqual(try vault.apiKey(), "openai-fixture")
    }

    func testRoundTripAndSecretSeparation() throws {
        let vault = try open()
        XCTAssertNil(try vault.load())
        XCTAssertTrue(secrets.values.isEmpty)
        try vault.setAPIKey(" synthetic-fixture ")
        try vault.save(note)
        let first = try Data(contentsOf: file)
        XCTAssertNil(first.range(of: note))
        XCTAssertNil(first.range(of: Data("synthetic-fixture".utf8)))
        try vault.save(note)
        XCTAssertNotEqual(try Data(contentsOf: file), first)
        let reopened = try open()
        XCTAssertEqual(try reopened.apiKey(), "synthetic-fixture")
        XCTAssertThrowsError(try reopened.setAPIKey("invalid\nheader"))
        try reopened.setAPIKey(nil)
        XCTAssertNil(try reopened.apiKey())
        XCTAssertEqual(try reopened.load(), note)
    }

    func testKnowledgeCiphertextReopensInIsolatedCopyWithOriginalKey() throws {
        let source = try KnowledgeSource(kind: .note, title: "Synthetic.md", bytes: note)
        let writer = try open()
        try writer.save(JSONEncoder().encode([source]))
        let bytes = try Data(contentsOf: file)
        XCTAssertNil(bytes.range(of: note))
        XCTAssertNil(bytes.range(of: Data(source.title.utf8)))

        let copy = folder.appendingPathComponent("copy")
        let reopened = try Vault(folder: copy, secrets: secrets)
        try bytes.write(to: copy.appendingPathComponent("history.v1.enc"))
        let plaintext = try XCTUnwrap(reopened.load())
        let sources = try JSONDecoder().decode([KnowledgeSource].self, from: plaintext)
        XCTAssertEqual(sources, [source])
    }

    func testLibraryUsesItsOwnKeyAndNeverReplacesALostOne() throws {
        let vault = try open()
        XCTAssertNil(try vault.library(create: false))
        XCTAssertTrue(secrets.values.isEmpty)
        let source = try KnowledgeSource(kind: .note, title: "Synthetic.md", bytes: note)
        try XCTUnwrap(vault.library(create: true)).add(source)
        let file = folder.appendingPathComponent("library.v1.db")
        let bytes = try Data(contentsOf: file)
        XCTAssertNil(bytes.range(of: note))
        XCTAssertThrowsError(try Library(file: file, key: XCTUnwrap(secrets.values["history"])))
        XCTAssertEqual(try open().library(create: false)?.sources(), [source])

        // Neither store may create a new key while the other still needs the old one.
        secrets.values.removeAll()
        XCTAssertThrowsError(try open().library(create: true))
        XCTAssertThrowsError(try open().save(note))
        XCTAssertTrue(secrets.values.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testMissingAndWrongKeysDoNotReplaceHistory() throws {
        let writer = try open()
        try writer.save(note)
        let original = try Data(contentsOf: file)
        secrets.values.removeAll()
        XCTAssertThrowsError(try open().load())
        XCTAssertThrowsError(try writer.save(Data()))
        XCTAssertTrue(secrets.values.isEmpty)
        secrets.values["history"] = Data(repeating: 0, count: 32)
        XCTAssertThrowsError(try open().load())
        XCTAssertThrowsError(try writer.save(Data()))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testTamperedCiphertextAndStaleWriter() throws {
        let writer = try open()
        try writer.save(note)
        let reader = try open()
        XCTAssertEqual(try reader.load(), note)
        try writer.save(Data())
        XCTAssertThrowsError(try reader.save(note))
        var bytes = try Data(contentsOf: file)
        bytes[0] ^= 1
        try bytes.write(to: file)
        XCTAssertThrowsError(try reader.load())
        XCTAssertThrowsError(try reader.save(note))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
