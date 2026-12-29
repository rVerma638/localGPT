import ChatCore
import Foundation
import HummingbirdTesting
import NIOCore
import XCTest
@testable import HomeServer

/// Files that belong to a chat, and changing which files a chat asks about.
final class ChatFileTests: HomeTestCase {
    private let gate = Data("The gate opens with the wombat key.\n".utf8), shed = Data("The shed holds the heron ladder.\n".utf8)

    /// Adds a file to a chat that hasn't started, as the page would.
    private func attach(_ browser: Browser, _ name: String, _ content: Data) async throws -> String {
        let view = try await browser.add(name, content, to: "/api/chat-files")
        XCTAssertEqual(view["onlyInChats"] as? Bool, true)
        let entry = try XCTUnwrap(view["entry"] as? [String: Any])
        return try XCTUnwrap(entry["id"] as? String)
    }

    @discardableResult
    private func ask(_ browser: Browser, _ provider: String, _ text: String, in chat: String? = nil, project: String? = nil, files: [String]? = nil) async throws -> String {
        var form: [String: Any] = ["text": text]
        if let chat { form["chat"] = chat } else { (form["provider"], form["model"]) = (provider, "small") }
        form["project"] = project
        form["files"] = files
        let made = try await browser.object(.post, "/api/messages", form), id = try XCTUnwrap(made["id"] as? String)
        let reply = try await browser.finishedReply(in: id)
        XCTAssertEqual(reply["state"] as? String, "done")
        return id
    }

    /// The chat, or nil if the question was refused because a file is gone.
    private func trySending(_ browser: Browser, _ form: [String: Any]) async throws -> String? {
        let response = try await browser.client.execute(uri: "/api/messages", method: .post, headers: [
            .authorization: "Bearer " + (browser.session ?? ""), .origin: "http://localhost", .contentType: "application/json"
        ], body: ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: form))) { $0 }
        guard response.status == .ok else {
            XCTAssertEqual(response.status, .notFound)
            return nil
        }
        return (try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])?["id"] as? String
    }

    private func titles(_ browser: Browser, _ chat: String) async throws -> [String] {
        let view = try await browser.object(.get, "/api/chats/\(chat)")
        return (view["files"] as? [[String: Any]] ?? []).compactMap { ($0["entry"] as? [String: Any])?["title"] as? String }.sorted()
    }

    private func left(_ server: HomeServer, _ name: String = "Sam") throws -> [String] {
        let person = try XCTUnwrap(try server.store.account(named: name)).account
        return try server.store.chatFiles(of: person.id)?.entries().map(\.title).sorted() ?? []
    }

    func testAFileGoesToTheProviderOnlyWithAQuestionAndStaysInItsChat() async throws {
        try await withHome { owner, server, fake, provider in
            XCTAssertNil(try server.store.chatFiles(of: try XCTUnwrap(try server.store.account(named: "Sam")).account.id), "no file is made before it is needed")
            let file = try await self.attach(owner, "Gate.txt", self.gate)
            var sent = await fake.requests
            XCTAssertEqual(sent, [])
            // It is nowhere but in chats.
            let files = try await owner.files()
            XCTAssertEqual(files, [:])
            let found = try await owner.call(.post, "/api/files/search", ["text": "wombat"]) as? [Any]
            XCTAssertEqual(found?.count, 0)
            try await owner.call(.post, "/api/digests", ["name": "Daily", "files": [file]], expect: 404)

            let other = try await self.ask(owner, provider, "Which wombat key?")
            sent = await fake.requests
            XCTAssertFalse(sent.joined().contains("The gate opens"), "another chat doesn't use it")
            let chat = try await self.ask(owner, provider, "Which wombat key?", files: [file])
            sent = await fake.requests
            XCTAssertTrue(sent.last?.contains("The gate opens with the wombat key.") == true)
            let names = try await self.titles(owner, chat), none = try await self.titles(owner, other)
            XCTAssertEqual([names, none], [["Gate.txt"], []])
            // The next question keeps the file without naming it, and its text can be read.
            try await self.ask(owner, provider, "And the wombat key again?", in: chat)
            sent = await fake.requests
            XCTAssertEqual(sent.last?.components(separatedBy: "The gate opens").count, 2)
            let reading = try await owner.object(.get, "/api/files/\(file)")
            XCTAssertEqual((reading["file"] as? [String: Any])?["onlyInChats"] as? Bool, true)
        }
    }

    func testFilesCanBeAddedToAChatAndTakenOutOfIt() async throws {
        try await withHome { owner, server, fake, provider in
            let chat = try await self.ask(owner, provider, "Good morning")
            let gate = try await self.attach(owner, "Gate.txt", self.gate)
            try await owner.add("Shed.txt", self.shed)
            let library = try await owner.files(), shed = try XCTUnwrap(library["Shed.txt"])
            try await self.ask(owner, provider, "Where is the wombat key, and the heron ladder?", in: chat, files: [gate, shed, gate])
            var sent = await fake.requests, names = try await self.titles(owner, chat)
            XCTAssertTrue(sent.last?.contains("The gate opens") == true && sent.last?.contains("The shed holds") == true)
            XCTAssertEqual(names, ["Gate.txt", "Shed.txt"])

            try await self.ask(owner, provider, "Where is the wombat key, and the heron ladder?", in: chat, files: [shed])
            sent = await fake.requests
            names = try await self.titles(owner, chat)
            XCTAssertFalse(sent.last?.contains("The gate opens") == true)
            XCTAssertEqual(names, ["Shed.txt"])
            // An earlier answer has it as a source, so it can still be opened there.
            XCTAssertEqual(try self.left(server), ["Gate.txt"])
            try await owner.call(.delete, "/api/chat-files/\(gate)", expect: 204)
            XCTAssertEqual(try self.left(server), ["Gate.txt"])

            try await self.ask(owner, provider, "Thank you", in: chat, files: [])
            sent = await fake.requests
            names = try await self.titles(owner, chat)
            XCTAssertFalse(sent.last?.contains("The shed holds") == true)
            XCTAssertEqual(names, [])
            // Deleting the chat takes its own file along, and leaves the person's.
            try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            XCTAssertEqual(try self.left(server), [])
            let kept = try await owner.files()
            XCTAssertEqual(kept["Shed.txt"], shed)
        }
    }

    func testAQuestionThatIsRefusedChangesNothing() async throws {
        try await withHome { owner, server, fake, provider in
            let gate = try await self.attach(owner, "Gate.txt", self.gate), shed = try await self.attach(owner, "Shed.txt", self.shed)
            let chat = try await self.ask(owner, provider, "Which wombat key?", files: [gate]), before = await fake.requests.count
            // Nothing in the files matches, a file is unknown, and a reply is still running.
            try await owner.call(.post, "/api/messages", ["chat": chat, "text": "zeppelin", "files": [shed, gate]], expect: 400)
            try await owner.call(.post, "/api/messages", ["chat": chat, "text": "wombat", "files": [UUID().uuidString]], expect: 404)
            var names = try await self.titles(owner, chat)
            XCTAssertEqual(names, ["Gate.txt"])
            var sent = await fake.requests.count
            XCTAssertEqual(sent, before)
            try await owner.call(.post, "/api/messages", ["chat": chat, "text": "please wait for the wombat"])
            try await owner.call(.post, "/api/messages", ["chat": chat, "text": "heron", "files": [shed]], expect: 409)
            await fake.release()
            _ = try await owner.finishedReply(in: chat)
            names = try await self.titles(owner, chat)
            XCTAssertEqual(names, ["Gate.txt"])
            // The same question sent twice changes the files once and asks once.
            let form: [String: Any] = ["id": "once", "chat": chat, "text": "heron ladder", "files": [shed]]
            try await owner.call(.post, "/api/messages", form)
            _ = try await owner.finishedReply(in: chat)
            sent = await fake.requests.count
            try await owner.call(.post, "/api/messages", form)
            let again = await fake.requests.count
            XCTAssertEqual(again, sent)
            names = try await self.titles(owner, chat)
            XCTAssertEqual(names, ["Shed.txt"])
            XCTAssertEqual(try self.left(server), ["Gate.txt", "Shed.txt"])
        }
    }

    func testAFileThatWasNeverSentGoes() async throws {
        try await withHome { owner, server, _, provider in
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account
            let taken = try await self.attach(owner, "Gate.txt", self.gate)
            try await owner.call(.delete, "/api/chat-files/\(taken)", expect: 204)
            try await owner.call(.delete, "/api/chat-files/\(taken)", expect: 404)
            XCTAssertEqual(try self.left(server), [])
            try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "wombat", "files": [taken]], expect: 404)

            let used = try await self.attach(owner, "Gate.txt", self.gate)
            try await self.ask(owner, provider, "Which wombat key?", files: [used])
            _ = try await self.attach(owner, "Forgotten.txt", Data("Forgotten\n".utf8))
            try server.store.clearChatFiles(of: sam)
            XCTAssertEqual(try self.left(server), ["Forgotten.txt", "Gate.txt"], "it may still be about to be sent")
            try server.store.clearChatFiles(of: sam, now: Date(timeIntervalSinceNow: HomeStore.unsentLifetime + 60))
            XCTAssertEqual(try self.left(server), ["Gate.txt"])
        }
    }

    /// Two tabs hold the same file in questions that aren't sent yet. What one does must not reach the other.
    func testTheSameFileInTwoDraftsIsTwoFiles() async throws {
        try await withHome { owner, server, fake, provider in
            for content in [self.gate, Data(String(repeating: "The gate opens with the wombat key.\n", count: 40_000).utf8)] {
                let first = try await self.attach(owner, "Gate.txt", content), second = try await self.attach(owner, "Copy.txt", content)
                XCTAssertNotEqual(first, second)
                try await owner.call(.delete, "/api/chat-files/\(first)", expect: 204)
                let chat = try await self.ask(owner, provider, "Which wombat key?", files: [second])
                let sent = await fake.requests, names = try await self.titles(owner, chat)
                XCTAssertTrue(sent.last?.contains("The gate opens") == true)
                XCTAssertEqual(names, ["Copy.txt"], "under the name it was added with")
                try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            }
            XCTAssertEqual(try self.left(server), [])
        }
    }

    func testDeletingAChatLeavesTheSameFileInADraft() async throws {
        try await withHome { owner, server, _, provider in
            let old = try await self.attach(owner, "Gate.txt", self.gate), chat = try await self.ask(owner, provider, "Which wombat key?", files: [old])
            let again = try await self.attach(owner, "Gate.txt", self.gate)
            try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            try await owner.call(.get, "/api/files/\(old)", expect: 404)
            let next = try await self.ask(owner, provider, "Which wombat key?", files: [again]), names = try await self.titles(owner, next)
            XCTAssertEqual(names, ["Gate.txt"])
        }
    }

    /// A file that waited long is cleared away while its question is sent. Either the question goes and the file stays, or neither.
    func testAFileIsNeverClearedFromUnderItsQuestion() async throws {
        try await withHome { owner, server, _, provider in
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account
            for turn in 0..<20 {
                let file = try server.store.addChatFile(try FileImport.content(title: "Old.txt", bytes: self.gate), for: sam, now: Date(timeIntervalSinceNow: -HomeStore.unsentLifetime * 2))
                async let cleared: Void = {
                    try await Task.sleep(for: .milliseconds(turn % 5))
                    try await server.replies.alone { try server.store.clearChatFiles(of: sam) }
                }()
                let chat = try await self.trySending(owner, ["provider": provider, "model": "small", "text": "Which wombat key?", "files": [file.id.uuidString]])
                try await cleared
                XCTAssertEqual(try server.store.chatFiles(of: sam.id)?.entries().contains { $0.id == file.id }, chat != nil)
                guard let chat else { continue }
                _ = try await owner.finishedReply(in: chat)
                try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            }
        }
    }

    /// Two chats can also list one file, when a question is asked again in a new chat. It stays until both are gone.
    func testTwoChatsShareAFile() async throws {
        try await withHome { owner, server, _, provider in
            let first = try await self.attach(owner, "Gate.txt", self.gate)
            let one = try await self.ask(owner, provider, "Which wombat key?", files: [first]), two = try await self.ask(owner, provider, "Which wombat key?", files: [first])
            try await owner.call(.delete, "/api/chats/\(one)", expect: 204)
            XCTAssertEqual(try self.left(server), ["Gate.txt"])
            try await self.ask(owner, provider, "The wombat key?", in: two)
            // Someone may also remove it for good. The chat can still be read, but its answers go nowhere any more.
            try await owner.call(.delete, "/api/files/\(first)")
            for files in [nil, [String]()] {
                var form: [String: Any] = ["chat": two, "text": "wombat"]
                form["files"] = files
                try await owner.call(.post, "/api/messages", form, expect: 404)
            }
            try await owner.call(.get, "/api/chats/\(two)")
        }
    }

    func testEachRefusedFileSaysWhyAndIsNotKept() async throws {
        try await withHome { owner, server, fake, _ in
            for (name, content) in [("Photo.jpg", Data([0xFF, 0xD8, 0xFF, 0x00])), ("Empty.txt", Data(" \n".utf8)), ("Broken.pdf", Data("%PDF-1.7 nothing".utf8)), ("", self.gate)] {
                let answer = try await owner.add(name, content, to: "/api/chat-files", expect: 400)
                XCTAssertFalse((answer["error"] as? String ?? "").isEmpty, name)
            }
            XCTAssertEqual(try self.left(server), [])
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
        }
    }

    func testNobodyElseReachesIt() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let file = try await self.attach(kim, "Gate.txt", self.gate), chat = try await self.ask(kim, provider, "Which wombat key?", files: [file])
            let before = await fake.requests.count
            owner.received = ""
            // Not even the owner of the home.
            for path in ["", "/original", "/pages/1"] { try await owner.call(.get, "/api/files/\(file)\(path)", expect: 404) }
            try await owner.call(.delete, "/api/files/\(file)", expect: 404)
            try await owner.call(.delete, "/api/chat-files/\(file)", expect: 404)
            try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "wombat", "files": [file]], expect: 404)
            // The same file of someone else is a file of their own.
            let own = try await self.attach(owner, "Mine.txt", self.gate)
            XCTAssertNotEqual(own, file)
            XCTAssertFalse(owner.received.contains("Gate.txt"))
            let after = await fake.requests.count
            XCTAssertEqual(after, before)
            try await self.ask(kim, provider, "The wombat key again?", in: chat)

            // Without access it is closed to Kim too, and there again afterwards.
            let people = try await owner.people(), id = try XCTUnwrap(people["Kim"]?["id"] as? String)
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": false])
            try await kim.call(.get, "/api/files/\(file)", expect: 401)
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": true])
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            try await self.ask(kim, provider, "The wombat key again?", in: chat)
        }
    }

    /// The conversation so far goes along with every question, so leaving the file out isn't enough.
    func testAFileThatWasTakenAwayEndsTheChatsThatUsedIt() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await owner.add("Shed.txt", self.shed, shared: true)
            let files = try await kim.files(), shed = try XCTUnwrap(files["Shed.txt"]), gate = try await self.attach(kim, "Gate.txt", self.gate)
            let chat = try await self.ask(kim, provider, "Where are the wombat key and the heron ladder?", files: [shed, gate])
            // This one left the file out while Kim could still use it.
            let without = try await self.ask(kim, provider, "Where is the heron ladder?", files: [shed])
            try await self.ask(kim, provider, "And the wombat key?", in: without, files: [gate])
            let other = try await self.ask(kim, provider, "Which wombat key?", files: [gate])
            try await owner.call(.delete, "/api/files/\(shed)")
            let before = await fake.requests.count
            for id in [chat, without] {
                try await kim.call(.post, "/api/messages", ["chat": id, "text": "wombat key"], expect: 404)
                try await kim.call(.post, "/api/messages", ["chat": id, "text": "wombat key", "files": [gate]], expect: 404)
                try await kim.call(.get, "/api/chats/\(id)")
            }
            let after = await fake.requests.count
            XCTAssertEqual(after, before)
            try await self.ask(kim, provider, "Which wombat key?", in: other)
        }
    }

    func testInAProjectItStaysWithThePersonWhoAddedIt() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let projects = try await owner.call(.post, "/api/projects", ["name": "Garden"]) as? [[String: Any]]
            let garden = try XCTUnwrap(projects?.first?["id"] as? String)
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            let file = try await self.attach(kim, "Gate.txt", self.gate)
            let chat = try await self.ask(kim, provider, "Which wombat key?", project: garden, files: [file])
            for browser in [owner, kim] {
                let list = try await browser.object(.get, "/api/files?project=\(garden)")
                XCTAssertEqual((list["files"] as? [Any])?.count, 0)
            }
            try await owner.call(.get, "/api/files/\(file)", expect: 404)
            // A project's file works only in the project's chats, also when it is added later.
            try await owner.add("Shed.txt", self.shed, project: garden)
            let list = try await kim.object(.get, "/api/files?project=\(garden)")
            let shed = try XCTUnwrap(((list["files"] as? [[String: Any]])?.first?["entry"] as? [String: Any])?["id"] as? String)
            let own = try await self.ask(kim, provider, "Good morning"), before = await fake.requests.count
            try await kim.call(.post, "/api/messages", ["chat": own, "text": "heron ladder", "files": [shed]], expect: 404)
            var sent = await fake.requests.count
            XCTAssertEqual(sent, before)
            try await self.ask(kim, provider, "heron ladder", in: chat, files: [file, shed])

            // Someone who is out of the project can't open the chat, and its file waits with it.
            let people = try await owner.people(), id = try XCTUnwrap(people["Kim"]?["id"] as? String)
            try await owner.call(.delete, "/api/projects/\(garden)/members/\(id)")
            sent = await fake.requests.count
            try await kim.call(.post, "/api/messages", ["chat": chat, "text": "wombat", "files": [file]], expect: 404)
            let after = await fake.requests.count
            XCTAssertEqual(after, sent)
            let account = try XCTUnwrap(try server.store.account(named: "Kim")).account
            try server.store.clearChatFiles(of: account, [try XCTUnwrap(UUID(uuidString: file))], now: Date(timeIntervalSinceNow: HomeStore.unsentLifetime * 2))
            XCTAssertEqual(try self.left(server, "Kim"), ["Gate.txt"])
        }
    }

    func testTheDemoReadsNoFile() async throws {
        try await withHome { owner, _, _, _ in
            let file = try await self.attach(owner, "Gate.txt", self.gate)
            let demo = try await owner.object(.post, "/api/messages", ["provider": Demo.id.uuidString, "model": Demo.model, "text": "Hello"])
            let chat = try XCTUnwrap(demo["id"] as? String)
            _ = try await owner.finishedReply(in: chat)
            try await owner.call(.post, "/api/messages", ["chat": chat, "text": "wombat", "files": [file]], expect: 400)
        }
    }

    func testABackupHasItAndNoTextIsReadableOnDisk() async throws {
        let server = try server(), store = server.store
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            try await self.setUp(owner, server)
            _ = try await self.attach(owner, "Gate.txt", self.gate)
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
            for word in ["wombat", "Gate.txt"] { XCTAssertNil(bytes.range(of: Data(word.utf8)), name) }
        }
        let saved = try XCTUnwrap(try store.account(named: "Sam")), sam = saved.account
        let code = try store.backupCode(for: sam.id, password: saved.password, replace: false)
        let made = try store.prepareBackup(for: sam.id), whole = folder.appendingPathComponent("whole")
        var data = made.header
        for part in made.files { data.append(try Data(contentsOf: part)) }
        try data.write(to: whole)
        let target = folder.appendingPathComponent("restored")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let restored = try HomeStore.prepareRestore(whole, code: code, in: target, key: Data(repeating: 9, count: 32)).install()
        XCTAssertEqual(try restored.chatFiles(of: sam.id)?.entries().map(\.title), ["Gate.txt"])
    }
}
