import CryptoKit
import XCTest
@testable import ChatCore

/// Everything here is invented, and written into a temporary folder in the formats of localGPT.app.
final class DesktopReaderTests: XCTestCase {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = Data(repeating: 6, count: 32)
    private var folder: URL { base.appendingPathComponent("app") }
    private var scratch: URL { base.appendingPathComponent("scratch") }
    private let due = Date(timeIntervalSince1970: 1_767_268_800)

    override func setUpWithError() throws {
        for folder in [folder, scratch] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: base) }

    // MARK: Samples

    private func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    private func write(_ history: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: history)
        let sealed = try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: Data("localGPT/history/v1".utf8))
        try XCTUnwrap(sealed.combined).write(to: folder.appendingPathComponent("history.v1.enc"))
    }

    private var libraryFile: URL { folder.appendingPathComponent("library.v1.db") }
    private var libraryKey: Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), info: Data("localGPT/library/v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
    }

    private func note(_ title: String, _ text: String, _ kind: KnowledgeSource.Kind = .note) throws -> KnowledgeSource {
        try KnowledgeSource(kind: kind, title: title, bytes: Data(text.utf8))
    }

    private func chat(_ mode: Mode = .openAI, _ workspace: AssistantContext? = nil, answered: Bool = true) -> Conversation {
        var chat = Conversation(mode: mode, model: "sample-model", workspace: workspace)
        chat.append(prompt: "Where is the heron?", reply: "By the pond [S1].")
        if !answered { chat.checkpoint("And the otter?") }
        return chat
    }

    private func ticket(_ id: UUID, _ action: [String: Any]) throws -> [String: Any] {
        ["id": id.uuidString, "action": action, "timing": try json(ScheduleTiming.daily(hour: 7, minute: 30, zoneID: "UTC")),
         "first": due.timeIntervalSinceReferenceDate, "created": due.timeIntervalSinceReferenceDate, "isolated": true,
         "secret": Data(repeating: 8, count: 32).base64EncodedString()]
    }

    private func receipt(_ ticket: UUID, _ citations: [KnowledgeMatch], secret: UInt8 = 8) throws {
        let place = folder.appendingPathComponent("Digests/" + ticket.uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let name = String(due.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + ".receipt"
        let report = try JSONSerialization.data(withJSONObject: ["due": due.timeIntervalSinceReferenceDate, "citations": try json(citations)])
        let sealed = try AES.GCM.seal(report, using: SymmetricKey(data: Data(repeating: secret, count: 32)),
                                      authenticating: Data("localGPT/digest/v1/\(ticket)/\(name)".utf8))
        try XCTUnwrap(sealed.combined).write(to: place.appendingPathComponent(name))
    }

    private func read(_ key: Data? = nil) throws -> DesktopReader { try DesktopReader(folder: folder, key: key ?? self.key, scratch: scratch) }

    private func assertRefused(_ expected: DesktopReadError, _ why: String = "", line: UInt = #line) {
        XCTAssertThrowsError(try read(), why, line: line) { XCTAssertEqual($0 as? DesktopReadError, expected, why, line: line) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), [], "no copy is left", line: line)
    }

    /// Every file with its bytes and the time it changed, and every folder.
    private func image() throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: folder.path).map { name in
            let file = folder.appendingPathComponent(name)
            let found = try FileManager.default.attributesOfItem(atPath: file.path)
            let bytes = found[.type] as? FileAttributeType == .typeDirectory ? "folder" : SHA256.hash(data: try Data(contentsOf: file)).description
            return (name, "\(bytes) \(String(describing: found[.modificationDate])) \(String(describing: found[.posixPermissions]))")
        })
    }

    // MARK: Reading

    func testTheLatestVersionIsReadWholeAndUnchanged() throws {
        let week = try note("Week.md", "- [ ] renew permit\n"), fact = try note("Gate code", "The gate opens at nine.", .fact)
        let long = FileImport.document(title: "Lease.pdf", format: .pdf, bytes: Data("invented pdf bytes".utf8),
                                       sections: [TextSection(number: 1, text: "A lease")], length: 1, unread: 0)
        let lease: UUID
        do {
            let library = try Library(file: libraryFile, key: libraryKey)
            try library.add(week)
            try library.add(fact)
            lease = try library.add(long)
        }
        let first = chat(.nvidia, .library([week.id, lease])), second = chat(.demo, .note(week.id), answered: false)
        let action: [String: Any] = ["id": UUID().uuidString, "name": "Mornings", "sourceIDs": [week.id.uuidString]]
        let unused: [String: Any] = ["id": UUID().uuidString, "name": "Unused", "sourceIDs": [week.id.uuidString]]
        let current = UUID(), earlier = UUID()
        try write(["chats": try json([first, second]), "libraryModel": "sample-model", "adminInstructions": "Be brief.",
                   "actions": [action, unused], "digest": try ticket(current, action), "previousDigests": [try ticket(earlier, action)]])
        let match = KnowledgeMatch(sourceID: week.id, fingerprint: week.fingerprint, line: 1)
        try receipt(current, [match])

        let before = try image()
        do {
            let reader = try read(), found = reader.contents
            XCTAssertEqual(found.chats.map(\.id), [first.id, second.id], "in the same order")
            XCTAssertEqual(found.chats.map(\.service), [.nvidia, .demo])
            XCTAssertEqual(found.chats[0].title, "Where is the heron?")
            XCTAssertEqual(found.chats[1].lines.map(\.kind), [.question, .answer, .unanswered])
            XCTAssertEqual(found.chats[1].lines.map(\.text), ["Where is the heron?", "By the pond [S1].", "And the otter?"])
            XCTAssertEqual(found.chats[0].lines.map(\.id), first.messages.map(\.id))
            XCTAssertEqual(Set(found.chats[0].files), [week.id, lease])
            XCTAssertEqual(found.items.map(\.kind), ["note", "fact", "pdf"])
            XCTAssertEqual(found.items.map(\.title), ["Week.md", "Gate code", "Lease.pdf"])
            XCTAssertEqual(try reader.original(of: lease), long.original)
            XCTAssertEqual(try reader.original(of: fact.id), Data(fact.text.utf8))
            XCTAssertThrowsError(try reader.original(of: UUID()))
            XCTAssertEqual(found.digests.map(\.name), ["Mornings", "Unused"])
            XCTAssertEqual(found.schedules.map(\.id), [current, earlier])
            XCTAssertEqual(found.schedules.map(\.isCurrent), [true, false])
            XCTAssertEqual(found.schedules[0].timing, .daily(hour: 7, minute: 30, zoneID: "UTC"))
            XCTAssertEqual(found.runs, [.init(schedule: current, name: "Mornings", due: due, citations: [match])])
            XCTAssertEqual(found.instructions, "Be brief.")
            XCTAssertEqual(found.problems, [.unanswered(1)])
            for file in FileManager.default.enumerator(atPath: scratch.path)! {
                let url = scratch.appendingPathComponent(file as! String)
                if let bytes = try? Data(contentsOf: url) { XCTAssertNil(bytes.range(of: Data("renew permit".utf8)), "the copy stays encrypted") }
            }
        }
        XCTAssertEqual(try image(), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), [], "the copy goes away")
    }

    func testEveryEarlierVersion() throws {
        let source = try note("Week.md", "- [ ] renew permit\n")
        let action: [String: Any] = ["id": UUID().uuidString, "name": "Mornings", "sourceIDs": [source.id.uuidString]]
        for marker in ["model", "defaultModel", "scheduleModel", "actionModel", "instructionsModel", "referenceModel"] {
            var history: [String: Any] = ["chats": try json([chat()]), marker: "sample-model"]
            if marker != "model" { history["sources"] = try json([source]) }
            let id = UUID()
            if marker == "scheduleModel" {
                // Weekly only, before digests had names.
                var old = try ticket(id, action)
                old["action"] = nil
                old["timing"] = nil
                old["week"] = ["weekday": 2, "hour": 8, "minute": 15, "zoneID": "Europe/Paris"] as [String: Any]
                old["sourceIDs"] = [source.id.uuidString]
                history["digest"] = old
            } else if marker == "actionModel" { history["actions"] = [action] }
            try write(history)
            let before = try image(), reader = try read(), found = reader.contents
            XCTAssertEqual(found.chats.count, 1, marker)
            XCTAssertNil(found.instructions, marker)
            XCTAssertEqual(found.problems, [], marker)
            XCTAssertEqual(found.items.map(\.title), marker == "model" ? [] : ["Week.md"], marker)
            if marker != "model" { XCTAssertEqual(try reader.original(of: source.id), Data(source.text.utf8), marker) }
            if marker == "scheduleModel" {
                XCTAssertEqual(found.digests, [.init(id: id, name: "Digest", files: [source.id])])
                XCTAssertEqual(found.schedules.map(\.timing), [.weekly(weekday: 2, hour: 8, minute: 15, zoneID: "Europe/Paris")])
            }
            XCTAssertEqual(try image(), before, marker)
        }
    }

    func testALibraryWithoutHistory() throws {
        do { try Library(file: libraryFile, key: libraryKey).add(try note("Week.md", "- [ ] renew permit\n")) }
        let found = try read().contents
        XCTAssertEqual(found.items.count, 1)
        XCTAssertEqual(found.chats, [])
        XCTAssertEqual(found.problems, [])
    }

    // MARK: Refusing

    func testUnknownVersionsAreRefused() throws {
        let plain: [String: Any] = ["chats": try json([chat()]), "model": "sample-model"]
        try write(plain.merging(["toolsModel": "sample-model"]) { $1 })
        assertRefused(.newer, "a field from a later version")
        var odd = try XCTUnwrap(json([chat()]) as? [[String: Any]]), messages = try XCTUnwrap(odd[0]["messages"] as? [[String: Any]])
        messages[0]["role"] = "tool"
        odd[0]["messages"] = messages
        try write(["chats": odd, "model": "sample-model"])
        assertRefused(.newer, "a kind of message from a later version")

        try write(plain)
        for name in ["history.v2.enc", "library.v2.db"] {
            let file = folder.appendingPathComponent(name)
            try Data("later".utf8).write(to: file)
            assertRefused(.newer, name)
            try FileManager.default.removeItem(at: file)
        }
        do {
            let library = try Library(file: libraryFile, key: libraryKey)
            try library.db.execute("PRAGMA user_version = 2")
        }
        let before = try image()
        assertRefused(.newer, "a later library")
        XCTAssertEqual(try image(), before)
    }

    func testDamageAndWrongKeysAreRefused() throws {
        assertRefused(.nothing)
        try Data().write(to: folder.appendingPathComponent("history.writer"))
        assertRefused(.nothing)
        let source = try note("Secret heron.md", "- [ ] renew permit\n")
        try write(["chats": try json([chat()]), "libraryModel": "sample-model"])
        do { try Library(file: libraryFile, key: libraryKey).add(source) }
        for wrong in [Data(repeating: 1, count: 32), Data(repeating: 6, count: 16)] {
            XCTAssertThrowsError(try read(wrong)) { XCTAssertEqual($0 as? DesktopReadError, .key) }
        }

        let good = try Data(contentsOf: libraryFile)
        try Data().write(to: libraryFile)
        assertRefused(.damaged, "an empty library")
        XCTAssertEqual(try Data(contentsOf: libraryFile), Data(), "and it stays empty")
        try good.write(to: libraryFile)
        do {
            let library = try Library(file: libraryFile, key: libraryKey)
            try library.db.execute("UPDATE original SET bytes = 'other'")
        }
        assertRefused(.damaged, "bytes that don't match their fingerprint")
        try good.write(to: libraryFile)

        for broken in [["chats": []], ["chats": "none", "model": "m"], ["model": "m"]] as [[String: Any]] {
            try write(broken)
            assertRefused(.damaged, "\(broken.keys)")
        }
        var bytes = try Data(contentsOf: folder.appendingPathComponent("history.v1.enc"))
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: folder.appendingPathComponent("history.v1.enc"))
        assertRefused(.key)
    }

    func testAChangeWhileReadingIsNoticed() throws {
        try write(["chats": try json([chat()]), "model": "sample-model"])
        XCTAssertThrowsError(try DesktopReader(folder: folder, key: key, scratch: scratch) {
            try self.write(["chats": try self.json([self.chat(), self.chat()]), "model": "sample-model"])
        }) { XCTAssertEqual($0 as? DesktopReadError, .inUse) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.path), [])
        XCTAssertEqual(try read().contents.chats.count, 2)
    }

    // MARK: What is missing

    func testMissingPartsAreExplainedWithoutPersonalContent() throws {
        let gone = UUID(), id = UUID()
        let action: [String: Any] = ["id": UUID().uuidString, "name": "Private mornings", "sourceIDs": [gone.uuidString]]
        try write(["chats": try json([chat(.openAI, .library([gone])), chat(.openAI, .digest("result")), chat(answered: false), chat(answered: false)]),
                   "libraryModel": "sample-model", "actions": [action], "digest": try ticket(id, action), "job": ["id": UUID().uuidString]])
        try receipt(id, [], secret: 7)
        try Data().write(to: folder.appendingPathComponent("Digests/\(id)/stopped"))

        let found = try read().contents
        XCTAssertEqual(found.problems, [.libraryMissing, .chatsWithoutFiles(1), .chatsAboutResults(1), .unanswered(2), .replyWaiting,
                                        .digestsWithoutFiles(1), .unreadableResults(1)])
        XCTAssertEqual(found.chats.count, 4, "chats are still there")
        XCTAssertEqual(found.schedules.map(\.isCurrent), [false], "it was stopped")
        XCTAssertEqual(found.runs, [])
        let words = found.problems.map(\.message).joined(separator: "\n")
        for text in ["heron", "otter", "Private", gone.uuidString, folder.path, "sample-model"] { XCTAssertFalse(words.contains(text), text) }
        for error in [DesktopReadError.nothing, .key, .newer, .damaged, .inUse, .disk] { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }

    func testATextInBothPlacesIsListedOnce() throws {
        let same = try note("Week.md", "- [ ] renew permit\n"), old = try note("Trip.md", "pack")
        do {
            let library = try Library(file: libraryFile, key: libraryKey)
            try library.add(same)
            try library.add(try note("Trip.md", "pack and lock").keeping(old.id))
        }
        try write(["chats": try json([chat()]), "referenceModel": "sample-model", "sources": try json([same, old])])
        let reader = try read()
        XCTAssertEqual(reader.contents.items.map(\.id), [same.id, old.id])
        XCTAssertEqual(reader.contents.problems, [.differentCopies(1)])
        XCTAssertEqual(try reader.original(of: old.id), Data("pack and lock".utf8))
    }
}
