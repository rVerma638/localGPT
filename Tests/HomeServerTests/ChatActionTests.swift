import ChatCore
import CryptoKit
import Foundation
import HTTPTypes
import XCTest
@testable import HomeServer

final class ChatActionTests: HomeTestCase {
    private func ask(_ browser: Browser, _ provider: String, _ text: String, in chat: String? = nil) async throws -> String {
        var body: [String: Any] = ["provider": provider, "model": "small", "text": text]
        if let chat { body["chat"] = chat }
        let started = try await browser.object(.post, "/api/messages", body)
        let id = try XCTUnwrap(started["id"] as? String)
        _ = try await browser.finishedReply(in: id)
        return id
    }

    private func chats(_ browser: Browser) async throws -> [[String: Any]] {
        let found = try await browser.call(.get, "/api/chats") as? [[String: Any]]
        return try XCTUnwrap(found)
    }

    private func search(_ browser: Browser, _ text: String, _ filter: [String: Any]? = nil) async throws -> [[String: Any]] {
        var form: [String: Any] = ["text": text]
        form["filter"] = filter
        let found = try await browser.call(.post, "/api/chats/search", form) as? [[String: Any]]
        return try XCTUnwrap(found)
    }

    func testRenamePinAndArchive() async throws {
        try await withHome { browser, _, fake, provider in
            let id = try await self.ask(browser, provider, "Plan a picnic")
            var chat = try await browser.object(.patch, "/api/chats/\(id)", ["title": "  Summer picnic ", "pinned": true])
            XCTAssertEqual(chat["title"] as? String, "Summer picnic")
            XCTAssertEqual(chat["pinned"] as? Bool, true)
            XCTAssertEqual(chat["archived"] as? Bool, false)
            for title in ["", "   ", "two\nlines", String(repeating: "a", count: 101)] {
                try await browser.call(.patch, "/api/chats/\(id)", ["title": title], expect: 400)
            }
            chat = try await browser.object(.patch, "/api/chats/\(id)", ["archived": true])
            XCTAssertEqual(chat["title"] as? String, "Summer picnic")
            XCTAssertEqual(chat["pinned"] as? Bool, true)

            // An archived chat can be read. Nothing is sent from it until it is restored.
            let before = await fake.requests.count
            try await browser.call(.get, "/api/chats/\(id)")
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "More"], expect: 409)
            let after = await fake.requests.count
            XCTAssertEqual(before, after)
            let messages = try await browser.object(.get, "/api/chats/\(id)")["messages"] as? [Any]
            XCTAssertEqual(messages?.count, 2)
            try await browser.call(.patch, "/api/chats/\(id)", ["archived": false])
            _ = try await self.ask(browser, provider, "More", in: id)
        }
    }

    func testFoldersHoldChatsAndNothingElse() async throws {
        try await withHome { browser, _, fake, provider in
            func folders() async throws -> [String: String] {
                let chats = try await self.chats(browser)
                return Dictionary(uniqueKeysWithValues: chats.map { ($0["id"] as? String ?? "", $0["folder"] as? String ?? "none") })
            }
            let picnic = try await self.ask(browser, provider, "Plan a picnic"), boiler = try await self.ask(browser, provider, "Reset the boiler")
            var all = try await folders()
            XCTAssertEqual(all, [picnic: "", boiler: ""])
            try await browser.call(.patch, "/api/chats/\(picnic)", ["folder": "  Trips "])
            // The same folder in other letters, however it is typed.
            try await browser.call(.patch, "/api/chats/\(boiler)", ["folder": "TRIPS"])
            all = try await folders()
            XCTAssertEqual(all, [picnic: "Trips", boiler: "Trips"])
            for name in ["two\nlines", String(repeating: "a", count: 61)] {
                try await browser.call(.patch, "/api/chats/\(picnic)", ["folder": name], expect: 400)
                try await browser.call(.put, "/api/folders", ["from": "Trips", "to": name], expect: 400)
            }

            // Pinning, archiving and restoring leave the folder alone.
            for change in [["pinned": true], ["archived": true], ["archived": false, "pinned": false]] {
                let chat = try await browser.object(.patch, "/api/chats/\(picnic)", change)
                XCTAssertEqual(chat["folder"] as? String, "Trips")
            }
            _ = try await self.ask(browser, provider, "More", in: picnic)
            try await browser.call(.patch, "/api/chats/\(boiler)", ["folder": "House"])
            try await browser.call(.put, "/api/folders", ["from": "Trips", "to": "trips"])
            all = try await folders()
            XCTAssertEqual(all, [picnic: "trips", boiler: "House"])
            try await browser.call(.put, "/api/folders", ["from": "trips", "to": "house"])
            all = try await folders()
            XCTAssertEqual(all, [picnic: "House", boiler: "House"])

            // Removing a folder keeps every chat and message.
            try await browser.call(.put, "/api/folders", ["from": "House", "to": ""])
            all = try await folders()
            XCTAssertEqual(all, [picnic: "", boiler: ""])
            let messages = try await browser.object(.get, "/api/chats/\(picnic)")["messages"] as? [Any]
            XCTAssertEqual(messages?.count, 4)
            for name in ["House", "Never", ""] { try await browser.call(.put, "/api/folders", ["from": name, "to": "Other"], expect: 404) }
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 3)
        }
    }

    /// The same folder name with two people is two folders.
    func testFoldersOfOnePersonAreNoOneElses() async throws {
        try await withHome { owner, _, _, provider in
            let member = Browser(owner.client)
            try await member.join(try await owner.invite("Kim"))
            let mine = try await self.ask(owner, provider, "Mine"), theirs = try await self.ask(member, provider, "Theirs")
            try await owner.call(.patch, "/api/chats/\(mine)", ["folder": "Secret"])
            try await owner.call(.patch, "/api/chats/\(theirs)", ["folder": "Secret"], expect: 404)
            try await member.call(.put, "/api/folders", ["from": "Secret", "to": "Seen"], expect: 404)
            try await member.call(.patch, "/api/chats/\(theirs)", ["folder": "secret"])
            let chats = try await self.chats(member)
            XCTAssertEqual(chats.map { $0["folder"] as? String }, ["secret"], "not the owner's spelling, which would show that theirs exists")
            try await owner.call(.put, "/api/folders", ["from": "Secret", "to": ""])
            let kept = try await self.chats(member)
            XCTAssertEqual(kept.map { $0["folder"] as? String }, ["secret"])
        }
    }

    func testSearchReadsTitlesAndMessages() async throws {
        try await withHome { browser, _, _, provider in
            let picnic = try await self.ask(browser, provider, "Where is the café by the lake?")
            let boiler = try await self.ask(browser, provider, "How do I reset the boiler?")
            try await browser.call(.patch, "/api/chats/\(boiler)", ["title": "Heating", "archived": true])

            var found = try await self.search(browser, "CAFE lake")
            XCTAssertEqual(found.map { $0["chat"] as? String }, [picnic])
            XCTAssertEqual(found.first?["excerpt"] as? String, "Where is the café by the lake?")
            XCTAssertNotNil(found.first?["message"])
            found = try await self.search(browser, "heating")
            XCTAssertEqual(found.map { $0["chat"] as? String }, [boiler])
            XCTAssertEqual(found.first?["archived"] as? Bool, true)
            XCTAssertNil(found.first?["message"])
            // The replies match too, and the newest chat comes first.
            found = try await self.search(browser, "hello there")
            XCTAssertEqual(found.map { $0["chat"] as? String }, [boiler, picnic])
            found = try await self.search(browser, "lake boiler")
            XCTAssertTrue(found.isEmpty)
            found = try await self.search(browser, "100%_")
            XCTAssertTrue(found.isEmpty)
            found = try await self.search(browser, "  ")
            XCTAssertTrue(found.isEmpty)
            try await browser.call(.post, "/api/chats/search", ["text": String(repeating: "a", count: 501)], expect: 400)
            try await browser.call(.delete, "/api/chats/\(picnic)", expect: 204)
            found = try await self.search(browser, "lake")
            XCTAssertTrue(found.isEmpty)
        }
    }

    func testFiltersNarrowASearch() async throws {
        try await withHome { browser, server, _, provider in
            let old = try await self.ask(browser, provider, "Reset the boiler"), new = try await self.ask(browser, provider, "Boiler noise")
            // The first chat was written on one day, and continued much later.
            _ = try await self.ask(browser, provider, "Still leaking", in: old)
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account)
            let chats = try server.store.chats(of: sam)
            try chats.db.locked {
                try chats.db.execute("UPDATE message SET created = 1000 WHERE id IN (SELECT id FROM message WHERE chat_id = ? ORDER BY id LIMIT 2)", [.text(old)])
                try chats.db.execute("UPDATE message SET created = 5000 WHERE created > 5000")
                try chats.db.execute("UPDATE chat SET model = 'other-model' WHERE id = ?", [.text(new)])
            }
            func found(_ text: String, _ filter: [String: Any]) async throws -> Set<String> {
                Set(try await self.search(browser, text, filter).compactMap { $0["chat"] as? String })
            }
            let cases: [(String, [String: Any], Set<String>)] = [
                ("", [:], []), ("boiler", [:], [old, new]),
                ("", ["model": "other-model"], [new]), ("boiler", ["model": "other-model"], [new]), ("leaking", ["model": "other-model"], []),
                ("", ["provider": provider], [old, new]), ("", ["provider": UUID().uuidString], []),
                // Both ends of a range, and a chat that has messages on both sides of it.
                ("", ["after": 1000, "before": 1001], [old]), ("", ["after": 1001, "before": 5000], []), ("", ["after": 5000], [old, new]), ("", ["before": 1000], []),
                // The words must have been written then.
                ("leaking", ["before": 2000], []), ("reset", ["before": 2000], [old]), ("leaking", ["after": 5000, "provider": provider], [old]),
                ("' OR 1=1 --", ["model": "' OR 1=1 --"], [])
            ]
            for (text, filter, expected) in cases {
                let chats = try await found(text, filter)
                XCTAssertEqual(chats, expected, "\(text) \(filter)")
            }
            try await browser.call(.post, "/api/chats/search", ["text": "", "filter": ["provider": "not an ID"]], expect: 400)

            // The filters find another person's chats no more than the words do.
            let member = Browser(browser.client)
            try await member.join(try await browser.invite("Kim"))
            let theirs = try await self.search(member, "", ["provider": provider])
            XCTAssertTrue(theirs.isEmpty)
        }
    }

    /// Not even the owner can find or change another person's chats.
    func testOtherPeopleCannotFindOrChangeAChat() async throws {
        try await withHome { owner, _, _, provider in
            let member = Browser(owner.client)
            try await member.join(try await owner.invite("Kim"))
            let id = try await self.ask(member, provider, "A surprise party")
            for change in [["title": "Seen"], ["pinned": true], ["archived": true]] as [[String: Any]] {
                try await owner.call(.patch, "/api/chats/\(id)", change, expect: 404)
            }
            let found = try await self.search(owner, "surprise")
            XCTAssertTrue(found.isEmpty)
            let chat = try await member.object(.get, "/api/chats/\(id)")["chat"] as? [String: Any]
            XCTAssertEqual(chat?["title"] as? String, "A surprise party")
            XCTAssertEqual(chat?["pinned"] as? Bool, false)
            XCTAssertEqual(chat?["archived"] as? Bool, false)

            let person = try await owner.people()["Kim"]
            let kim = try XCTUnwrap(person?["id"] as? String)
            try await owner.call(.patch, "/api/admin/people/\(kim)", ["access": false])
            try await member.call(.patch, "/api/chats/\(id)", ["title": "Late"], expect: 401)
            try await member.call(.post, "/api/chats/search", ["text": "party"], expect: 401)
            let stranger = Browser(owner.client)
            try await stranger.call(.patch, "/api/chats/\(id)", ["title": "Hi"], expect: 401)
            try await stranger.call(.post, "/api/chats/search", ["text": "party"], expect: 401)
        }
    }

    func testChatsFromTheLastVersionAreNeitherPinnedNorArchived() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("old.db"), id = UUID()
        do {
            let old = try CipherDatabase(file: file, key: key)
            try old.locked {
                try old.execute("""
                CREATE TABLE chat(id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, provider_id TEXT NOT NULL,
                    provider_name TEXT NOT NULL, model TEXT NOT NULL, updated INTEGER NOT NULL, files TEXT NOT NULL DEFAULT '[]');
                CREATE TABLE message(id INTEGER PRIMARY KEY AUTOINCREMENT, chat_id TEXT NOT NULL REFERENCES chat(id) ON DELETE CASCADE,
                    role TEXT NOT NULL, text TEXT NOT NULL, state TEXT NOT NULL, note TEXT NOT NULL,
                    input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, created INTEGER NOT NULL, citations TEXT NOT NULL DEFAULT '');
                INSERT INTO chat VALUES ('\(id.uuidString)', 'Picnic', '\(UUID().uuidString)', 'Fake', 'small', 5, '[]');
                INSERT INTO message VALUES (1, '\(id.uuidString)', 'user', 'By the lake', 'done', '', 0, 0, 5, '');
                PRAGMA user_version = 2;
                """)
            }
        }
        for _ in 1...2 {
            let store = try ChatStore(try CipherDatabase(file: file, key: key))
            let chat = try store.chat(id)
            XCTAssertFalse(chat.pinned || chat.archived)
            XCTAssertEqual(try store.search("LAKE").map(\.chat), [id])
        }
    }
}
