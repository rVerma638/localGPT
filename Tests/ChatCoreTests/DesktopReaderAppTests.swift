import XCTest
@testable import ChatCore
@testable import Desktop

/// The reader against files that localGPT.app's own code writes, so the invented samples can't drift from the real format.
final class DesktopReaderAppTests: XCTestCase {
    private final class Secrets: VaultSecrets {
        var values: [String: Data] = [:]
        func read(_ account: String) throws -> Data? { values[account] }
        func add(_ data: Data, for account: String) throws { values[account] = data }
        func replace(_ data: Data?, for account: String) throws { values[account] = data }
    }

    func testTheAppsOwnFilesAreRead() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("app"), scratch = base.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let secrets = Secrets(), note = try KnowledgeSource(kind: .note, title: "Week.md", bytes: Data("- [ ] renew permit".utf8))

        let action = DigestAction(id: UUID(), name: "Mornings", sourceIDs: [note.id])
        let due = Date(timeIntervalSince1970: 1_767_268_800)
        // An isolated ticket keeps its results in the temporary folder, never in the person's own.
        let ticket = DigestTicket(action: action, timing: .daily(hour: 7, minute: 30, zoneID: "UTC"), first: due, isolated: true)
        try ticket.prepare()
        defer { ticket.cleanUp() }
        let citation = KnowledgeMatch(sourceID: note.id, fingerprint: note.fingerprint, line: 1)
        try ticket.publish(DigestReport(due: due, citations: [citation]))

        var chat = Conversation(mode: .nvidia, model: "sample-model", workspace: .library([note.id]))
        chat.append(prompt: "What is open?", reply: "The permit.")
        do {
            let vault = try Vault(folder: folder, secrets: secrets)
            try vault.save(JSONEncoder().encode(ChatModel.History(chats: [chat], model: "sample-model", job: nil, hasLibrary: true, digest: ticket,
                                                                  previousDigests: [], actions: [action], adminInstructions: "Be brief.")))
            try XCTUnwrap(vault.library(create: true)).add(note)
        }
        let results = folder.appendingPathComponent("Digests")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ticket.directory, to: results.appendingPathComponent(ticket.id.uuidString))

        let reader = try DesktopReader(folder: folder, key: XCTUnwrap(secrets.values["history"]), scratch: scratch), found = reader.contents
        XCTAssertEqual(found.problems, [])
        XCTAssertEqual(found.chats.map(\.id), [chat.id])
        XCTAssertEqual(found.chats.first?.files, [note.id])
        XCTAssertEqual(found.items.map(\.id), [note.id])
        XCTAssertEqual(try reader.original(of: note.id), Data(note.text.utf8))
        XCTAssertEqual(found.digests, [.init(id: action.id, name: "Mornings", files: [note.id])])
        XCTAssertEqual(found.schedules, [.init(id: ticket.id, digest: action.id, timing: ticket.timing, first: due, isCurrent: true)])
        XCTAssertEqual(found.runs, [.init(schedule: ticket.id, name: "Mornings", due: due, citations: [citation])])
        XCTAssertEqual(found.instructions, "Be brief.")
    }
}
