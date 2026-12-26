@testable import HomeServer
import Foundation
import XCTest

/// Memory: only facts that a person agreed to, only where they belong, and only while they stay as agreed.
final class MemoryTests: HomeTestCase {
    private func add(_ browser: Browser, _ title: String, _ text: String, project: String? = nil, shared: Bool = false) async throws -> (id: String, print: String) {
        var form: [String: Any] = ["title": title, "text": text, "shared": shared]
        form["project"] = project
        return try entry(title, in: try await browser.object(.post, "/api/facts", form))
    }

    private func entry(_ title: String, in list: [String: Any]) throws -> (id: String, print: String) {
        let entries = (list["files"] as? [[String: Any]] ?? []).compactMap { $0["entry"] as? [String: Any] }
        let found = try XCTUnwrap(entries.first { $0["title"] as? String == title })
        return (try XCTUnwrap(found["id"] as? String), try XCTUnwrap(found["fingerprint"] as? String))
    }

    private func remember(_ browser: Browser, _ fact: (id: String, print: String), expect status: Int = 200) async throws {
        try await browser.call(.put, "/api/memory/facts/\(fact.id)", ["remember": true, "fingerprint": fact.print], expect: status)
    }

    private func states(_ browser: Browser, _ project: String? = nil) async throws -> [String] {
        let view = try await browser.object(.get, "/api/memory" + (project.map { "?project=\($0)" } ?? ""))
        return (view["facts"] as? [[String: Any]] ?? []).map { "\($0["title"] ?? "") \($0["state"] ?? "")" }
    }

    func testOnlyAgreedFactsAreSentAndCorrectionsCount() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            var chat: String?
            /// What the provider gets with the next question in one ongoing chat.
            func sent(_ browser: Browser, chat old: String? = nil, _ form: [String: Any] = [:]) async throws -> String {
                let start: [String: Any] = old.map { ["chat": $0, "text": "What now?"] } ?? ["provider": provider, "model": "small", "text": "What now?"]
                let id = try await browser.object(.post, "/api/messages", start.merging(form) { $1 })["id"] as? String ?? ""
                if browser === owner { chat = id }
                _ = try await browser.finishedReply(in: id)
                return await fake.requests.last ?? ""
            }
            let tea = try await self.add(owner, "Tea", "Sam drinks green tea."), cat = try await self.add(owner, "Cat", "The cat is called Bo.")
            let kims = try await self.add(kim, "Shoes", "Kim wears size 39.")
            // Written down isn't remembered, remembered isn't turned on.
            try await self.remember(owner, tea)
            let off = try await sent(owner)
            XCTAssertFalse(off.contains("green tea"))
            try await owner.call(.put, "/api/memory", ["on": true])
            let on = try await sent(owner, chat: chat)
            XCTAssertTrue(on.contains("green tea"))
            XCTAssertFalse(on.contains("called Bo"), "nobody agreed to this one")
            // Nobody else's, and nobody can have another's remembered.
            try await kim.call(.put, "/api/memory", ["on": true])
            try await self.remember(kim, tea, expect: 404)
            try await self.remember(owner, kims, expect: 404)
            try await self.remember(kim, kims)
            let theirs = try await sent(kim)
            XCTAssertTrue(theirs.contains("size 39") && !theirs.contains("green tea"))
            // It goes along with files as well, and is not saved in the chat.
            let both = try await sent(owner, ["files": [cat.id], "text": "What is the cat called?"])
            XCTAssertTrue(both.contains("green tea") && both.contains("called Bo"))
            let saved = String(describing: try await owner.object(.get, "/api/chats/\(chat ?? "")"))
            XCTAssertFalse(saved.contains("green tea"))
            // A correction counts from the next question in the same chat.
            try await owner.call(.put, "/api/facts/\(tea.id)", ["title": "Tea", "text": "Sam drinks black tea."])
            let corrected = try await sent(owner, chat: chat)
            XCTAssertTrue(corrected.contains("black tea") && !corrected.contains("green tea"))
            // A yes to older words is refused.
            try await self.remember(owner, tea, expect: 409)
            try await owner.call(.put, "/api/memory/facts/\(cat.id)", ["remember": true], expect: 409)
            // Set aside, and forgotten for good.
            try await self.remember(owner, cat)
            try await owner.call(.put, "/api/memory/facts/\(cat.id)", ["remember": false])
            try await owner.call(.delete, "/api/files/\(tea.id)")
            let after = try await sent(owner)
            XCTAssertFalse(after.contains("tea") || after.contains("Bo") || after.contains("remember"), after)
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account.id
            XCTAssertEqual(try server.store.memory(of: sam).facts, [])
        }
    }

    func testAProjectsFactsStayThereAndNeedEachPersonsYes() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            var ids: [String] = []
            for name in ["Garden", "Attic"] {
                let list = try await owner.call(.post, "/api/projects", ["name": name]) as? [[String: Any]] ?? []
                ids.append(try XCTUnwrap(list.last?["id"] as? String))
            }
            let garden = ids[0], attic = ids[1]
            try await owner.call(.post, "/api/projects/\(garden)/members", ["name": "Kim"])
            func sent(_ browser: Browser, _ project: String?) async throws -> String {
                var form: [String: Any] = ["provider": provider, "model": "small", "text": "What now?"]
                form["project"] = project
                let id = try await browser.object(.post, "/api/messages", form)["id"] as? String ?? ""
                _ = try await browser.finishedReply(in: id)
                return await fake.requests.last ?? ""
            }
            let own = try await self.add(owner, "Tea", "Sam drinks green tea."), beans = try await self.add(owner, "Beans", "Beans go in the south bed.", project: garden)
            for browser in [owner, kim] { try await browser.call(.put, "/api/memory", ["on": true]) }
            for fact in [own, beans] { try await self.remember(owner, fact) }
            let here = try await sent(owner, garden), there = try await sent(owner, attic), plain = try await sent(owner, nil), kims = try await sent(kim, garden)
            XCTAssertTrue(here.contains("green tea") && here.contains("south bed"))
            for text in [there, plain] { XCTAssertTrue(text.contains("green tea") && !text.contains("south bed")) }
            XCTAssertFalse(kims.contains("south bed") || kims.contains("green tea"), "Kim agreed to nothing")
            // Kim changes the words. Sam's yes was for the old ones, and Kim's only for what Kim remembered.
            try await kim.call(.put, "/api/facts/\(beans.id)", ["title": "Beans", "text": "Beans go in the north bed."])
            var seen = try await self.states(owner, garden)
            XCTAssertEqual(seen, ["Tea used", "Beans changed"])
            let changed = try await sent(owner, garden)
            XCTAssertFalse(changed.contains(" bed"))
            let now = try self.entry("Beans", in: try await owner.object(.get, "/api/files?project=\(garden)"))
            for browser in [owner, kim] { try await self.remember(browser, now) }
            let again = try await sent(kim, garden)
            XCTAssertTrue(again.contains("north bed"))
            // Out of the project, Kim's yes brings nothing back.
            let id = try XCTUnwrap(try server.store.account(named: "Kim")).account.id
            try await owner.call(.delete, "/api/projects/\(garden)/members/\(id)")
            let gone = try await sent(kim, nil)
            XCTAssertFalse(gone.contains("north bed"))
            seen = try await self.states(kim)
            XCTAssertEqual(seen, [])
            try await kim.call(.get, "/api/memory?project=\(garden)", expect: 404)
        }
    }

    func testWhatCanBeRememberedAndHowMuch() async throws {
        try await withHome { owner, _, fake, provider in
            try await owner.call(.put, "/api/memory", ["on": true])
            let shared = try await self.add(owner, "Bins", "Bins go out on Monday.", shared: true)
            try await self.remember(owner, shared, expect: 400)
            let file = try self.entry("Note.txt", in: try await owner.add("Note.txt", Data("A note".utf8)))
            try await self.remember(owner, file, expect: 400)
            for (title, size) in [("First", 5000), ("Second", 4000), ("Third", 100)] {
                try await self.remember(owner, try await self.add(owner, title, String(repeating: title.lowercased() + " ", count: size / (title.count + 1))))
            }
            let seen = try await self.states(owner)
            XCTAssertEqual(seen, ["First used", "Second noRoom", "Third used"])
            let id = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"])["id"] as? String ?? ""
            _ = try await owner.finishedReply(in: id)
            let sent = await fake.requests.last ?? ""
            XCTAssertTrue(sent.contains("first first") && sent.contains("third third") && !sent.contains("second second"))
        }
    }
}
