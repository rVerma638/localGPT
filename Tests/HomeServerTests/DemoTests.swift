import Foundation
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer

final class DemoTests: HomeTestCase {
    private let demo: [String: Any] = ["provider": Demo.id.uuidString, "model": Demo.model]

    private func ask(_ text: String, _ more: [String: Any] = [:]) -> [String: Any] {
        demo.merging(["text": text]) { $1 }.merging(more) { $1 }
    }

    /// Runs with an owner and no provider, so no request could have an address to go to.
    private func withEmptyHome(_ body: @escaping (Browser, HomeServer) async throws -> Void) async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            try await self.setUp(browser, server)
            try await body(browser, server)
        }
    }

    private func assertLabelled(_ reply: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(reply["note"] as? String, Demo.note, file: file, line: line)
        XCTAssertTrue((reply["text"] as? String)?.hasPrefix("This is a demo reply.") == true, file: file, line: line)
        XCTAssertNil(reply["usage"], file: file, line: line)
    }

    func testADemoChatNeedsNoProviderAndSaysWhatItIs() async throws {
        try await withEmptyHome { browser, server in
            let choice = try await browser.object(.get, "/api/demo")
            XCTAssertEqual(choice["name"] as? String, "Offline demo")
            let chat = try await browser.object(.post, "/api/messages", self.ask("Plan a picnic", ["provider": choice["provider"]!, "model": choice["model"]!]))
            XCTAssertEqual(chat["demo"] as? Bool, true)
            XCTAssertEqual(chat["providerName"] as? String, "Offline demo")
            let id = try XCTUnwrap(chat["id"] as? String)
            let first = try await browser.finishedReply(in: id)
            XCTAssertEqual(first["state"] as? String, "done")
            self.assertLabelled(first)
            XCTAssertTrue((first["text"] as? String)?.contains("Plan a picnic") == true)

            // The chat keeps the demo, so the page needn't name it again.
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "And if it rains?"])
            let second = try await browser.finishedReply(in: id)
            self.assertLabelled(second)
            XCTAssertTrue((second["text"] as? String)?.contains("You began with: “Plan a picnic”") == true)
            let usage = try await browser.object(.get, "/api/usage")
            XCTAssertEqual((usage["used"] as? [String: Any])?["messages"] as? Int, 0)
        }
    }

    func testTheDemoIsNeverOfferedAsAModel() async throws {
        try await withHome { browser, server, fake, provider in
            func models() async throws -> [[String: Any]] {
                let list = try await browser.call(.get, "/api/models")
                return try XCTUnwrap(list as? [[String: Any]])
            }
            let offered = try await models()
            XCTAssertEqual(offered.map { $0["model"] as? String }, ["small"])
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hello"])
            let id = try XCTUnwrap(chat["id"] as? String)
            XCTAssertEqual(chat["demo"] as? Bool, false)
            _ = try await browser.finishedReply(in: id)

            // With no model left, the choice is empty and nothing takes the model's place.
            try await browser.call(.put, "/api/admin/providers/\(provider)/models", ["model": "small", "enabled": false])
            let none = try await models()
            XCTAssertTrue(none.isEmpty)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Still there?"], expect: 404)
            try await browser.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hello"], expect: 404)
            try await browser.call(.post, "/api/messages", ["text": "Hello"], expect: 400)
            try await browser.call(.put, "/api/models/preferred", self.demo, expect: 400)

            // A failing provider stays a failure too.
            try await browser.call(.put, "/api/admin/providers/\(provider)/models", ["model": "small", "enabled": true])
            await fake.fail(503)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Again"])
            let failed = try await browser.finishedReply(in: id)
            XCTAssertEqual(failed["state"] as? String, "failed")

            // The demo can't be moved to a provider's model halfway, and sends nothing to a provider that is there.
            let before = await fake.requests.count
            let shown = try await browser.object(.post, "/api/messages", self.ask("Try it"))
            let other = try XCTUnwrap(shown["id"] as? String)
            _ = try await browser.finishedReply(in: other)
            try await browser.call(.post, "/api/messages", ["chat": other, "provider": provider, "model": "small", "text": "And now?"])
            self.assertLabelled(try await browser.finishedReply(in: other))
            let after = await fake.requests.count
            XCTAssertEqual(before, after)
        }
    }

    func testADemoReplyCanBeStoppedAndIsKeptWhenReopened() async throws {
        try await withEmptyHome { browser, server in
            let chat = try await browser.object(.post, "/api/messages", self.ask("Hello", ["id": "once"]))
            let id = try XCTUnwrap(chat["id"] as? String), uuid = try XCTUnwrap(UUID(uuidString: id))
            // The same question again joins the first, and another has to wait.
            let again = try await browser.object(.post, "/api/messages", self.ask("Hello", ["id": "once"]))
            XCTAssertEqual(again["id"] as? String, id)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Too soon"], expect: 409)
            // A page that reloads joins the reply where it is.
            let watched = await server.replies.watch(uuid)
            var events = try XCTUnwrap(watched).makeAsyncIterator()
            var arrived = 0
            while arrived < 3, case .text(let text) = await events.next() { arrived += text.isEmpty ? 0 : 1 }
            try await browser.call(.post, "/api/chats/\(id)/stop", [:], expect: 204)
            let stopped = try await browser.finishedReply(in: id)
            XCTAssertEqual(stopped["state"] as? String, "stopped")
            XCTAssertEqual(stopped["note"] as? String, Demo.stopped)
            XCTAssertTrue((stopped["text"] as? String)?.hasPrefix("This is") == true)
            try await Task.sleep(for: .milliseconds(200))
            let later = try await browser.finishedReply(in: id)
            XCTAssertEqual(later["text"] as? String, stopped["text"] as? String, "nothing arrives after a stop")
        }
        // Another start of Home opens the same chat and can go on with it.
        let server = try server()
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            try await browser.call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"])
            let list = try await browser.call(.get, "/api/chats")
            let chat = try XCTUnwrap((list as? [[String: Any]])?.first)
            XCTAssertEqual(chat["demo"] as? Bool, true)
            let id = try XCTUnwrap(chat["id"] as? String)
            let view = try await browser.object(.get, "/api/chats/\(id)")
            XCTAssertEqual(view["available"] as? Bool, true)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Back again"])
            self.assertLabelled(try await browser.finishedReply(in: id))
        }
    }

    func testAnInterruptedDemoReplyDoesNotSpeakOfCharges() throws {
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery"))
        let chats = try store.chats(of: owner)
        let demo = try chats.create(provider: Demo.id, named: Demo.name, model: Demo.model, prompt: "Hello")
        let other = try chats.create(provider: UUID(), named: "Fake", model: "small", prompt: "Hello")
        for chat in [demo, other] { _ = try chats.begin("Hello", in: chat.id) }
        let reopened = try HomeStore(folder: folder, key: key).chats(of: owner)
        XCTAssertEqual(try reopened.messages(in: demo.id).last?.note, Demo.interrupted)
        XCTAssertEqual(try reopened.messages(in: other.id).last?.note.contains("may still charge"), true)
    }

    func testTheDemoKeepsTheRulesOfAChat() async throws {
        try await withEmptyHome { browser, server in
            try await browser.call(.post, "/api/messages", self.ask("Hello", ["model": "small"]), expect: 400)
            let files = try await browser.add("Week.md", Data("- [ ] water the plants".utf8))
            XCTAssertNotNil(files["files"])
            let ids = try await browser.files()
            try await browser.call(.post, "/api/messages", self.ask("Hello", ["files": [try XCTUnwrap(ids["Week.md"])]]), expect: 400)
            let owner = try XCTUnwrap(try server.store.account(named: "Sam")?.account)
            // A limit counts what providers may charge for, so it doesn't stop the demo.
            try server.store.setLimit(0, of: owner.id, by: owner.id)
            for number in 0..<ReplyCenter.perPerson { try await browser.call(.post, "/api/messages", self.ask("Hello \(number)")) }
            try await browser.call(.post, "/api/messages", self.ask("One more"), expect: 409)
            await server.replies.stopAll(of: owner.id)

            // Access that ended while the message arrived counts here as well.
            let chats = try server.store.chats(of: owner), count = try chats.chats().count
            do {
                _ = try await server.replies.startDemo(person: owner.id, store: chats, chat: nil, prompt: "Too late") { throw HomeError.signIn }
                XCTFail("The demo started without access.")
            } catch { XCTAssertEqual(error as? HomeError, .signIn) }
            XCTAssertEqual(try chats.chats().count, count)
            try await browser.call(.delete, "/api/session", expect: 204)
            try await browser.call(.get, "/api/demo", expect: 401)
            try await browser.call(.post, "/api/messages", self.ask("Hello"), expect: 401)
        }
    }
}
