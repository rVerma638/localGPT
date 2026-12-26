import Foundation
import HTTPTypes
import XCTest
@testable import HomeServer

final class LedgerTests: HomeTestCase {
    private let provider = Provider(id: UUID(), name: "Fake", kind: .openAI, address: URL(string: "https://example.com/v1")!, key: secret)

    private func ask(_ browser: Browser, _ provider: String, _ text: String) async throws {
        let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": text])
        _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
    }

    func testAMessageOverTheLimitIsNotSent() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let id = try XCTUnwrap(try server.store.account(named: "Kim")?.account.id)
            try await self.ask(kim, provider, "Hello")
            XCTAssertEqual(try server.store.usage(of: id).used, Usage(messages: 1, input: 11, output: 2))

            try await owner.call(.put, "/api/admin/people/\(id)/limit", ["tokens": 14])
            try await kim.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "One more"], expect: 403)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)
            let chats = try await kim.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 1, "a message that isn't sent leaves no empty chat")

            // Deleting chats does not give usage back.
            let own = try await kim.object(.get, "/api/usage")
            XCTAssertEqual(own["limit"] as? Int, 14)
            try await owner.call(.put, "/api/admin/people/\(id)/limit", ["tokens": 100_000])
            try await self.ask(kim, provider, "One more")
            try await owner.call(.put, "/api/admin/people/\(id)/limit", ["tokens": 0])
            try await kim.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Again"], expect: 403)
            try await owner.call(.put, "/api/admin/people/\(id)/limit", [:])
            try await self.ask(kim, provider, "Again")
            // Limits are for the person, not the home.
            XCTAssertEqual(try server.store.usage(of: id).used.messages, 3)
            try await self.ask(owner, provider, "Mine")
        }
    }

    func testOnlyWhatTheProviderMayChargeForCounts() async throws {
        try await withHome { owner, server, fake, provider in
            let id = try XCTUnwrap(try server.store.account(named: "Sam")?.account.id)
            try await self.ask(owner, provider, "please fail")
            try await self.ask(owner, provider, "please miss")
            XCTAssertEqual(try server.store.usage(of: id).used, Usage())
            // It broke off without a count, so the estimate stands: 6 bytes of reply are 2 tokens.
            try await self.ask(owner, provider, "please drop")
            let used = try server.store.usage(of: id).used
            XCTAssertEqual(used.messages, 1)
            XCTAssertEqual(used.output, 2)
            XCTAssertGreaterThan(used.input, 20)

            // A reply that is still arriving is already booked.
            let chat = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            XCTAssertEqual(try server.store.usage(of: id).used.messages, 2)
            try await owner.call(.post, "/api/chats/\(try XCTUnwrap(chat["id"] as? String))/stop", [:], expect: 204)
            XCTAssertEqual(try server.store.usage(of: id).used.messages, 2)
        }
    }

    func testLimitsStartAgainEachMonthAndCoverMessagesInFlight() throws {
        let store = try HomeStore(folder: folder, key: key)
        let owner = try store.createOwner(name: "Sam", password: PasswordHash("correct horse battery"))
        try store.setLimit(100, of: owner.id, by: owner.id)
        let now = Date()
        _ = try store.reserve(for: owner.id, provider: provider, model: "small", bytes: 180, now: now)
        // The first has not finished, and the two together would be over.
        XCTAssertThrowsError(try store.reserve(for: owner.id, provider: provider, model: "small", bytes: 180, now: now)) {
            XCTAssertEqual($0 as? HomeError, .monthlyLimit)
        }
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: HomeStore.month(of: now)))
        XCTAssertNoThrow(try store.reserve(for: owner.id, provider: provider, model: "small", bytes: 180, now: next))
    }

    func testWhoSeesUsageAndActivity() async throws {
        try await withHome { owner, server, _, provider in
            let alex = Browser(owner.client), kim = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            let link = try await owner.invite("Kim")
            try await kim.join(link)
            try await self.ask(kim, provider, "A private question")
            for path in ["/api/admin/usage", "/api/admin/activity"] { try await kim.call(.get, path, expect: 403) }
            func id(_ name: String) throws -> UUID { try XCTUnwrap(try server.store.account(named: name)?.account.id) }
            let kimID = try id("Kim"), alexID = try id("Alex"), sam = try id("Sam")
            try await kim.call(.put, "/api/admin/people/\(kimID)/limit", ["tokens": 5], expect: 403)
            // An admin limits members, not the owner, another admin or themselves.
            try await alex.call(.put, "/api/admin/people/\(kimID)/limit", ["tokens": 5_000])
            for other in [sam, alexID] { try await alex.call(.put, "/api/admin/people/\(other)/limit", ["tokens": 5], expect: 403) }
            try await owner.call(.put, "/api/admin/people/\(sam)/limit", ["tokens": -1], expect: 400)
            try await owner.call(.put, "/api/admin/people/\(sam)/limit", ["tokens": 9_000])
            try await owner.call(.patch, "/api/admin/people/\(kimID)", ["access": false])

            alex.received = ""
            try await alex.call(.get, "/api/admin/usage")
            let events = try await alex.call(.get, "/api/admin/activity") as? [[String: Any]]
            let first = try XCTUnwrap(events?.first)
            XCTAssertEqual(first["kind"] as? String, "accessOff")
            XCTAssertEqual(first["actor"] as? String, "Sam")
            XCTAssertEqual(first["subject"] as? String, "Kim")
            let kinds = Set(events?.compactMap { $0["kind"] as? String } ?? [])
            XCTAssertTrue(kinds.isSuperset(of: ["setUp", "providerAdded", "modelOn", "invited", "joined", "limitChanged"]), "\(kinds)")
            for text in ["A private question", link, secret, "a family password"] { XCTAssertFalse(alex.received.contains(text), text) }
        }
    }
}
