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

    private func home() throws -> (store: HomeStore, person: UUID) {
        let store = try HomeStore(folder: folder, key: key)
        return (store, try store.createOwner(name: "Sam", password: PasswordHash("correct horse battery")).id)
    }

    func testLimitsStartAgainEachMonth() throws {
        let (store, person) = try home()
        try store.setLimit(1000, of: person, by: person)
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: HomeStore.month(of: Date())))
        let last = next.addingTimeInterval(-1)
        func ask(_ now: Date) throws -> ReplyBill.Booking {
            try store.reserve(for: person, provider: provider, model: "small", bytes: 180, output: 900, now: now)
        }
        let late = try ask(last)
        XCTAssertEqual(late.output, 900)
        // The first has not finished, and the two together could be over.
        XCTAssertThrowsError(try ask(last)) { XCTAssertEqual($0 as? HomeError, .monthlyLimit) }
        let early = try ask(next)
        XCTAssertEqual(early.output, 900)
        // A reply counts in the month its question was sent, also when it ends in the next.
        try store.settle(late.entry, .served(TokenUsage(input: 70, output: 500), bytes: 9, .complete))
        XCTAssertEqual(try store.usage(of: person, now: next).used, Usage(messages: 1, input: 60, held: 900))
        try store.settle(early.entry, .served(TokenUsage(input: 70, output: 10), bytes: 9, .complete))
        XCTAssertEqual(try store.usage(of: person, now: next).used, Usage(messages: 1, input: 70, output: 10))
    }

    func testRepliesAtTheSameMomentShareWhatIsLeft() throws {
        let (store, person) = try home()
        let other = try HomeStore(folder: folder, key: key)
        try store.setLimit(3000, of: person, by: person)
        let kept = Bookings()
        DispatchQueue.concurrentPerform(iterations: 24) { number in
            if let booking = try? (number % 2 == 0 ? store : other).reserve(for: person, provider: provider, model: "small", bytes: 300, output: 1000) {
                kept.add(booking)
            }
        }
        // 100 for each question. Two whole replies fit, and a third is asked to be shorter.
        XCTAssertEqual(kept.all.map(\.output).sorted(), [700, 1000, 1000])
        XCTAssertEqual(try store.usage(of: person).used.total, 3000)
        // Whatever the providers do within that, the limit holds, and what wasn't used is there again.
        for booking in kept.all { try store.settle(booking.entry, .served(TokenUsage(input: 100, output: 50), bytes: 9, .complete)) }
        XCTAssertEqual(try store.usage(of: person).used, Usage(messages: 3, input: 300, output: 150))
        XCTAssertEqual(try store.reserve(for: person, provider: provider, model: "small", bytes: 300, output: 9000).output, 2450)
    }

    func testEachEndingIsCounted() throws {
        let (store, person) = try home()
        func used(_ outcome: ReplyBill.Outcome) throws -> Usage {
            try store.db.locked { try store.db.execute("DELETE FROM usage") }
            let booking = try store.reserve(for: person, provider: provider, model: "small", bytes: 300, output: 1000)
            try store.settle(booking.entry, outcome)
            return try store.usage(of: person).used
        }
        let none = TokenUsage(), counts = TokenUsage(input: 90, output: 40)
        XCTAssertEqual(try used(.notServed), Usage())
        XCTAssertEqual(try used(.served(counts, bytes: 30, .complete)), Usage(messages: 1, input: 90, output: 40))
        XCTAssertEqual(try used(.served(counts, bytes: 30, .atLimit)), Usage(messages: 1, input: 90, output: 40))
        // No count: a whole reply is known by its text, and one cut at the limit used all of it.
        XCTAssertEqual(try used(.served(none, bytes: 30, .complete)), Usage(messages: 1, input: 100, output: 10))
        XCTAssertEqual(try used(.served(none, bytes: 30, .atLimit)), Usage(messages: 1, input: 100, output: 1000))
        // Broken off: what arrived is shown, and the rest of the booking still counts.
        XCTAssertEqual(try used(.served(none, bytes: 30, .brokenOff)), Usage(messages: 1, input: 100, output: 10, held: 990))
        XCTAssertEqual(try used(.served(TokenUsage(input: 90, output: 1), bytes: 30, .brokenOff)), Usage(messages: 1, input: 90, output: 10, held: 990))
        // A provider that ignores the limit is counted in full.
        XCTAssertEqual(try used(.served(TokenUsage(input: 90, output: 5000), bytes: 30, .complete)), Usage(messages: 1, input: 90, output: 5000))
    }

    func testABookingOutlivesACrash() throws {
        let (store, person) = try home()
        _ = try store.reserve(for: person, provider: provider, model: "small", bytes: 300, output: 1000)
        XCTAssertEqual(try HomeStore(folder: folder, key: key).usage(of: person).used, Usage(messages: 1, input: 100, held: 1000))
    }

    func testUsageFromAnEarlierVersionIsKept() throws {
        let person: UUID
        do {
            let (store, id) = try home()
            person = id
            try store.db.locked {
                try store.db.execute("DROP INDEX usage_task; ALTER TABLE usage DROP COLUMN task_id; ALTER TABLE usage DROP COLUMN held; ALTER TABLE usage DROP COLUMN provider_id; DROP TABLE rate; DROP TABLE project_chat; DROP TABLE project_member; DROP TABLE project; DROP TABLE approval; DROP TABLE task_run; DROP TABLE task; PRAGMA user_version = 7")
                try store.db.execute("INSERT INTO usage(account_id, at, provider, model, input, output) VALUES (?, ?, 'Fake', 'small', 30, 4)",
                                     [.text(id.uuidString), .int(Int(Date().timeIntervalSince1970))])
            }
        }
        XCTAssertEqual(try HomeStore(folder: folder, key: key).usage(of: person).used, Usage(messages: 1, input: 30, output: 4))
    }

    /// Through the server, with a provider that holds its replies.
    func testTheProviderIsAskedForNoMoreThanIsLeft() async throws {
        try await withHome { owner, server, fake, provider in
            let id = try XCTUnwrap(try server.store.account(named: "Sam")?.account.id)
            func limit(_ tokens: Int) async throws { try await owner.call(.put, "/api/admin/people/\(id)/limit", ["tokens": tokens]) }
            func asked() async throws -> [Int] {
                try await fake.requests.map { try XCTUnwrap((JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["max_tokens"] as? Int) }
            }
            try await limit(10_000)
            let first = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let held = try server.store.usage(of: id).used
            XCTAssertEqual(held.held, 8192)
            try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait too"])
            XCTAssertEqual(try server.store.usage(of: id).used.total, 10_000)
            // Nothing is left for a third message, or for a test of a model.
            try await owner.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "And me"], expect: 403)
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"], expect: 403)
            let own = try await owner.object(.get, "/api/usage")
            XCTAssertNotNil((own["used"] as? [String: Any])?["held"] as? Int)

            // Stopped without a count: its whole booking still counts.
            try await owner.call(.post, "/api/chats/\(try XCTUnwrap(first["id"] as? String))/stop", [:], expect: 204)
            XCTAssertEqual(try server.store.usage(of: id).used.total, 10_000)
            // Every request that was sent named its share.
            for _ in 0..<100 where await fake.requests.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
            let shares = try await asked()
            XCTAssertEqual(shares.max(), 8192)
            XCTAssertLessThanOrEqual(shares.reduce(0, +), 10_000)
            XCTAssertEqual(shares.count, 2)
            await fake.release()
        }
    }

    private final class Bookings: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [ReplyBill.Booking] = []
        var all: [ReplyBill.Booking] { lock.withLock { kept } }
        func add(_ booking: ReplyBill.Booking) { lock.withLock { kept.append(booking) } }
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
