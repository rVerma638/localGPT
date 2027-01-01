@testable import ChatCore
import CryptoKit
import Foundation
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// Importing into a Home in a temporary folder, from invented data that the tests write.
final class MigrationImportTests: HomeTestCase {
    private let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let due = Date(timeIntervalSince1970: 1_767_268_800)

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: app)
        try super.tearDownWithError()
    }

    /// The IDs of what `write` made, as the source's own list of what should arrive.
    private struct Manifest {
        var note = UUID(), copy = UUID(), fact = UUID(), manual = UUID()
        var talk = UUID(), plain = UUID(), broken = UUID()
        var digest = UUID(), current = UUID(), old = UUID()
    }

    private func json(_ value: some Encodable) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed) }
    private func seal(_ data: Data, _ key: Data, _ purpose: String) throws -> Data {
        try XCTUnwrap(try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: Data(purpose.utf8)).combined)
    }

    /// Two notes with the same bytes, a fact, a manual with two pages, a chat that cites a page, one whose file is gone,
    /// a digest with a schedule in use, an earlier one, and results of both.
    private func write() throws -> Manifest {
        var ids = Manifest()
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let note = try KnowledgeSource(kind: .note, title: "Lake.md", bytes: Data("# Lake\n- [ ] renew the permit\n".utf8))
        let copy = try KnowledgeSource(kind: .note, title: "Lake again.md", bytes: Data("# Lake\n- [ ] renew the permit\n".utf8))
        let fact = try KnowledgeSource(kind: .fact, title: "Shed", bytes: Data("The shed opens at nine.".utf8))
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: DesktopSample.key), info: Data("localGPT/library/v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
        let library = try Library(file: app.appendingPathComponent("library.v1.db"), key: derived)
        try library.add(note)
        try library.add(copy)
        try library.add(fact)
        ids.manual = try library.add(try FileImport.document(title: "Manual.pdf", format: .pdf, bytes: Data("%PDF made up".utf8), sections: [
            TextSection(number: 1, text: "Unpack the kayak."), TextSection(number: 2, text: "The rudder needs a drop of oil each spring.")
        ], length: 2, unread: 0))
        (ids.note, ids.copy, ids.fact) = (note.id, copy.id, fact.id)

        let found = try XCTUnwrap(try Evidence.gather(for: "What does the rudder need?", in: library, scope: [ids.manual], history: [], byteLimit: 32_000))
        let page = try XCTUnwrap(found.references.first { $0.place.start == 2 })
        var talk = Conversation(mode: .openAI, model: "gone-model", workspace: .library([ids.manual, note.id]))
        talk.checkpoint("What does the rudder need?", references: found.references)
        talk.completeCheckpoint(reply: "A drop of oil [S\(page.number)].")
        var plain = Conversation(mode: .nvidia, model: "small")
        plain.append(prompt: "Hello", reply: "Hi")
        plain.checkpoint("Are you there?")
        var broken = Conversation(mode: .openAI, model: "small", workspace: .library([UUID()]))
        broken.append(prompt: "And this one?", reply: "It was about a file.")
        (ids.talk, ids.plain, ids.broken) = (talk.id, plain.id, broken.id)

        let action: [String: Any] = ["id": ids.digest.uuidString, "name": "Mornings", "sourceIDs": [note.id.uuidString, copy.id.uuidString]]
        let secret = Data(repeating: 8, count: 32)
        func ticket(_ id: UUID, _ hour: Int) throws -> [String: Any] {
            ["id": id.uuidString, "action": action, "timing": try json(ScheduleTiming.daily(hour: hour, minute: 30, zoneID: "UTC")),
             "first": due.timeIntervalSinceReferenceDate, "secret": secret.base64EncodedString()]
        }
        let history: [String: Any] = ["chats": try json([talk, plain, broken]), "libraryModel": "small", "adminInstructions": "Answer like a lighthouse keeper.",
                                      "actions": [action], "digest": try ticket(ids.current, 7), "previousDigests": [try ticket(ids.old, 9)]]
        try seal(try JSONSerialization.data(withJSONObject: history), DesktopSample.key, "localGPT/history/v1").write(to: app.appendingPathComponent("history.v1.enc"))
        for (id, days) in [(ids.current, [3, 2]), (ids.old, [1])] {
            let results = app.appendingPathComponent("Digests/" + id.uuidString)
            try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
            for day in days {
                let at = due.addingTimeInterval(Double(day) * 86_400).timeIntervalSinceReferenceDate, name = String(at.bitPattern, radix: 16) + ".receipt"
                let report: [String: Any] = ["due": at, "citations": [["sourceID": note.id.uuidString, "fingerprint": note.fingerprint, "line": 2]]]
                try seal(try JSONSerialization.data(withJSONObject: report), secret, "localGPT/digest/v1/\(id)/\(name)").write(to: results.appendingPathComponent(name))
            }
        }
        return ids
    }

    private func image(_ folder: URL) throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder.path).map { name in
            let file = folder.appendingPathComponent(name), found = try FileManager.default.attributesOfItem(atPath: file.path)
            let bytes = found[.type] as? FileAttributeType == .typeDirectory ? "folder" : SHA256.hash(data: try Data(contentsOf: file)).description
            return (name, "\(bytes) \(String(describing: found[.modificationDate]))")
        })
    }

    private func withDesktop(_ body: @escaping (Browser, HomeServer, Account) async throws -> Void) async throws {
        let server = try HomeServer(folder: folder, key: key, desktop: DesktopAccess(folder: app) { DesktopSample.key })
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            try await self.setUp(browser, server)
            try await self.openDesktop(browser)
            try await body(browser, server, try XCTUnwrap(try server.store.account(named: "Sam")?.account))
        }
    }

    /// Each kind as chosen, added, present and left.
    private func bring(_ browser: Browser, _ choice: [String: Any] = [:]) async throws -> [String: [Int]] {
        let parts = try await browser.object(.post, "/api/migration/import", choice)["parts"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: parts.map { part in
            (part["kind"] as? String ?? "", ["chosen", "added", "present", "left"].map { part[$0] as? Int ?? -1 })
        })
    }

    func testEverythingArrivesAsItWasAndOnlyOnce() async throws {
        let ids = try write(), before = try image(app)
        try await withDesktop { owner, server, sam in
            func here(_ id: UUID) -> UUID { HomeStore.imported(id, for: sam.id) }
            let found = try await self.bring(owner)
            XCTAssertEqual(found, ["chats": [3, 3, 0, 0], "files": [3, 2, 1, 0], "facts": [1, 1, 0, 0], "digests": [1, 1, 0, 0],
                                   "schedules": [2, 2, 0, 0], "results": [3, 3, 0, 0]])
            // Contents, byte by byte.
            let library = try server.store.library(of: sam.id)
            XCTAssertEqual(try library.entries().map(\.title), ["Lake.md", "Shed", "Manual.pdf"])
            XCTAssertEqual(try library.original(of: here(ids.manual)), Data("%PDF made up".utf8))
            XCTAssertEqual(try library.sources().map(\.text), ["# Lake\n- [ ] renew the permit\n", "The shed opens at nine."])
            // Chats keep their order, words and links.
            let chats = try server.store.chats(of: sam), list = try chats.chats()
            XCTAssertEqual(list.map(\.id), [ids.talk, ids.plain, ids.broken].map(here))
            XCTAssertEqual(list[0].files, [ids.manual, ids.note].sorted { $0.uuidString < $1.uuidString }.map(here))
            let talk = try chats.messages(in: here(ids.talk))
            XCTAssertEqual(talk.map(\.role), ["user", "assistant"])
            let citation = try XCTUnwrap(talk[1].citations?.first), entry = try XCTUnwrap(try library.entries().first { $0.id == here(ids.manual) })
            XCTAssertEqual(citation.reference.sourceID, entry.id)
            XCTAssertEqual(citation.fingerprint, entry.fingerprint)
            let passage = try XCTUnwrap(try library.passage(of: entry.id, ordinal: citation.reference.ordinal))
            XCTAssertTrue(passage.place == citation.reference.place && passage.text.contains("drop of oil"))
            let plain = try chats.messages(in: here(ids.plain))
            XCTAssertEqual(plain.map(\.text), ["Hello", "Hi", "Are you there?", ""])
            XCTAssertEqual(plain.map(\.state), [.done, .done, .done, .failed])
            // The digest covers the one copy that was kept, and its results point to it.
            let digest = try XCTUnwrap(try server.store.digests(of: sam.id).first)
            XCTAssertEqual(Set(digest.files), [here(ids.note)])
            let runs = try server.store.runs(of: sam.id)
            XCTAssertEqual(runs.map { $0.due.timeIntervalSince(self.due) / 86_400 }, [3, 2, 1], "newest first")
            XCTAssertEqual(runs[0].citations.first?.sourceID, here(ids.note))
            XCTAssertEqual(try self.image(self.app), before, "the app's data")
            let said = try await owner.object(.get, "/api/admin/instructions")["text"] as? String
            XCTAssertNotEqual(said, "Answer like a lighthouse keeper.", "it applies to everyone, and nobody asked for it")

            // Again, after the person has changed a few things.
            try await owner.call(.put, "/api/facts/\(here(ids.fact))", ["title": "Shed", "text": "The shed opens at ten."])
            try await owner.call(.patch, "/api/chats/\(here(ids.talk))", ["title": "Rudder"])
            let again = try await self.bring(owner, ["instructions": true])
            XCTAssertEqual(again, ["chats": [3, 0, 3, 0], "files": [3, 0, 3, 0], "facts": [1, 0, 1, 0], "digests": [1, 0, 1, 0],
                                   "schedules": [2, 0, 2, 0], "results": [3, 0, 3, 0]])
            XCTAssertEqual(try library.sources().last?.text, "The shed opens at ten.")
            XCTAssertEqual(try chats.chats().map(\.title).first, "Rudder")
            XCTAssertEqual(try server.store.runs(of: sam.id).count, 3)
            XCTAssertEqual(try server.store.instructions(), "Answer like a lighthouse keeper.")
        }
    }

    func testResultsThatTheAppMadeAreNotNew() async throws {
        _ = try write()
        try await withDesktop { owner, server, sam in
            // As if this home had been upgraded before the app made them.
            let chats = try server.store.chats(of: sam)
            try chats.db.locked { try chats.db.execute("UPDATE opened SET value = 0 WHERE kind = 'since'") }
            let found = try await self.bring(owner)
            XCTAssertEqual(found["results"], [3, 3, 0, 0])
            let news = try await owner.call(.get, "/api/notices") as? [[String: Any]]
            XCTAssertEqual(news?.count, 0)
            // Home's own results still are.
            try server.store.db.locked {
                try server.store.db.execute("INSERT INTO run(account_id, schedule_id, name, due, finished, files, citations, problem) SELECT account_id, schedule_id, 'Mine', due + 9, finished + 9, files, citations, problem FROM run LIMIT 1")
            }
            let next = try await owner.call(.get, "/api/notices") as? [[String: Any]]
            XCTAssertEqual(next?.compactMap { $0["name"] as? String }, ["Mine"])
        }
    }

    func testSchedulesStayPausedUntilTheMoveIsFinished() async throws {
        let ids = try write()
        try await withDesktop { owner, server, sam in
            _ = try await self.bring(owner)
            func states() throws -> [DigestSchedule.State] { try server.store.schedules(of: sam.id).map(\.state) }
            XCTAssertEqual(try states(), [.paused, .stopped])
            try server.store.runDue(now: Date().addingTimeInterval(86_400))
            XCTAssertEqual(try server.store.runs(of: sam.id).count, 3)
            let id = HomeStore.imported(ids.current, for: sam.id)
            try await owner.call(.patch, "/api/schedules/\(id)", ["active": true], expect: 409)
            // Not by way of stopping it first, and not after another import either.
            try await owner.call(.patch, "/api/schedules/\(id)", ["active": false])
            _ = try await self.bring(owner)
            try await owner.call(.patch, "/api/schedules/\(id)", ["active": true], expect: 409)
            XCTAssertEqual(try states(), [.stopped, .stopped])
        }
    }

    func testOnlyWhatIsChosenComesWithItsFiles() async throws {
        let ids = try write()
        try await withDesktop { owner, server, sam in
            let contents = try await owner.object(.post, "/api/migration/contents", [:])
            XCTAssertEqual((contents["files"] as? [[String: Any]])?.map { $0["title"] as? String }, ["Lake.md", "Lake again.md", "Manual.pdf"])
            XCTAssertEqual((contents["chats"] as? [[String: Any]])?.count, 3)
            let nothing: [String: Any] = ["chats": [String](), "files": [String](), "facts": [String](), "digests": [String]()]
            var found = try await self.bring(owner, nothing)
            XCTAssertTrue(found.values.allSatisfy { $0 == [0, 0, 0, 0] })
            found = try await self.bring(owner, nothing.merging(["chats": [ids.talk.uuidString]]) { $1 })
            XCTAssertEqual([found["chats"], found["files"], found["facts"]], [[1, 1, 0, 0], [2, 2, 0, 0], [0, 0, 0, 0]])
            found = try await self.bring(owner, nothing.merging(["digests": [ids.digest.uuidString], "schedules": false]) { $1 })
            XCTAssertEqual([found["digests"], found["schedules"], found["results"]], [[1, 1, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]])
            // Something that is no longer there.
            try await owner.call(.post, "/api/migration/import", ["facts": [UUID().uuidString]], expect: 409)
            XCTAssertEqual(try server.store.chats(of: sam).chats().count, 1)
        }
    }

    func testChatsFindTheirProviderNowOrLater() async throws {
        let ids = try write()
        try await withDesktop { owner, server, sam in
            let result = try await owner.object(.post, "/api/migration/import", [:])
            XCTAssertEqual(result["unmatched"] as? Int, 3)
            let id = HomeStore.imported(ids.plain, for: sam.id)
            var chat = try await owner.object(.get, "/api/chats/\(id)")
            XCTAssertEqual(chat["available"] as? Bool, false)
            try await owner.call(.post, "/api/messages", ["chat": id.uuidString, "text": "Hi"], expect: 404)
            let nvidia = Provider(id: UUID(), name: "Ours", kind: .compatible, address: try XCTUnwrap(URL(string: "https://integrate.api.nvidia.com/v1")), key: "synthetic-key-0000")
            try server.store.add(nvidia)
            try await owner.call(.put, "/api/admin/providers/\(nvidia.id)/models", ["model": "small", "enabled": true])
            let again = try await owner.object(.post, "/api/migration/import", [:])
            XCTAssertEqual(again["unmatched"] as? Int, 2)
            chat = try await owner.object(.get, "/api/chats/\(id)")
            XCTAssertEqual(chat["available"] as? Bool, true)
            XCTAssertEqual((chat["chat"] as? [String: Any])?["providerName"] as? String, "Ours")
            // The question that had no answer isn't sent along with a later one.
            XCTAssertEqual(ChatStore.history(try server.store.chats(of: sam).messages(in: id)).map(\.text), ["Hello", "Hi"])
        }
    }

    /// It stops between two of its three files, and the next one completes it.
    func testAnInterruptedImportIsCompletedByTheNext() async throws {
        _ = try write()
        try await withDesktop { owner, server, sam in
            try server.store.db.locked { try server.store.db.execute("CREATE TRIGGER broken BEFORE INSERT ON digest BEGIN SELECT RAISE(ABORT, 'made up'); END") }
            try await owner.call(.post, "/api/migration/import", [:], expect: 500)
            XCTAssertEqual(try server.store.chats(of: sam).chats().count, 3)
            XCTAssertEqual(try server.store.digests(of: sam.id).count, 0)
            try server.store.db.locked { try server.store.db.execute("DROP TRIGGER broken") }
            let found = try await self.bring(owner)
            XCTAssertEqual([found["chats"], found["files"], found["digests"], found["results"]], [[3, 0, 3, 0], [3, 0, 3, 0], [1, 1, 0, 0], [3, 3, 0, 0]])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: self.folder.path).filter { $0.contains("desktop-") }, [])
        }
    }

    func testOnlyTheOwnerAndOnlyWithASource() async throws {
        _ = try write()
        try await withDesktop { owner, server, _ in
            let alex = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            for path in ["contents", "import"] { try await alex.call(.post, "/api/migration/" + path, [:], expect: 403) }
            XCTAssertFalse(alex.received.contains("Lake"))
            let id = try XCTUnwrap(try server.store.account(named: "Alex")?.account)
            XCTAssertEqual(try server.store.chats(of: id).chats().count, 0)
        }
        try FileManager.default.removeItem(at: folder)
        try await withHome { owner, _, _, _ in
            for path in ["contents", "import"] { try await owner.call(.post, "/api/migration/" + path, [:], expect: 404) }
        }
    }
}
