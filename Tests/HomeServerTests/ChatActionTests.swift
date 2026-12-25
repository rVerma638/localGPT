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

    private func search(_ browser: Browser, _ text: String) async throws -> [[String: Any]] {
        let found = try await browser.call(.post, "/api/chats/search", ["text": text]) as? [[String: Any]]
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
