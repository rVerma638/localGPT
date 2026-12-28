import ChatCore
import Foundation
import XCTest
@testable import HomeServer

/// What someone hasn't opened yet, and that only they can tell.
final class NoticeTests: HomeTestCase {
    private func new(_ browser: Browser) async throws -> [[String: Any]] {
        let list = try await browser.call(.get, "/api/notices")
        return try XCTUnwrap(list as? [[String: Any]])
    }

    private func open(_ browser: Browser, _ results: [[String: Any]]) async throws -> [[String: Any]] {
        let named = results.map { ["kind": $0["kind"] ?? "", "id": $0["id"] ?? 0] }
        let list = try await browser.call(.post, "/api/notices/opened", ["results": named])
        return try XCTUnwrap(list as? [[String: Any]])
    }

    /// A digest of Kim's that ran by itself `times` times.
    private func digest(_ kim: Browser, _ server: HomeServer, times: Int) async throws {
        try await kim.add("Week.md", Data("- [ ] feed the wombat\n".utf8))
        let files = try await kim.files()
        let made = try await kim.object(.post, "/api/digests", ["name": "Open items", "files": [try XCTUnwrap(files["Week.md"])]])
        let id = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
        try await kim.call(.post, "/api/digests/\(id)/run", [:])
        try await kim.call(.post, "/api/digests/\(id)/schedules", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"])
        let day: Double = 86_400, today = (Date().timeIntervalSince1970 / day).rounded(.down) * day
        for number in 1...times { try server.store.runDue(now: Date(timeIntervalSince1970: today + Double(number) * day + 8 * 3600)) }
    }

    func testAScheduledResultIsNewUntilItsPersonOpensIt() async throws {
        try await withHome { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await self.digest(kim, server, times: 2)
            kim.received = ""
            var news = try await self.new(kim)
            XCTAssertFalse(kim.received.contains("wombat") || kim.received.contains("Week.md"), "a notice holds none of the result")
            XCTAssertEqual(news.map { $0["name"] as? String }, ["Open items", "Open items"], "the run by hand isn't news")
            XCTAssertEqual(news.map { $0["kind"] as? String }, ["digest", "digest"])
            XCTAssertEqual(news.map { $0["done"] as? Bool }, [true, true])
            XCTAssertEqual(news.map { $0["zone"] as? String }, ["UTC", "UTC"])

            // Nobody else sees it, and nobody else can mark it.
            let latest = news[0]
            let others = try await self.new(owner)
            XCTAssertTrue(others.isEmpty)
            let tried = try await self.open(owner, news)
            XCTAssertTrue(tried.isEmpty)
            news = try await self.new(kim)
            XCTAssertEqual(news.count, 2)

            // Opening one leaves the other new, also in another browser and after a restart.
            news = try await self.open(kim, [latest, ["kind": "digest", "id": 9999]])
            XCTAssertEqual(news.count, 1)
            XCTAssertNotEqual(news[0]["id"] as? Int, latest["id"] as? Int)
            let again = try HomeServer(folder: self.folder, key: self.key)
            try await again.application().test(.router) { client in
                let phone = Browser(client)
                try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
                let left = try await self.new(phone)
                XCTAssertEqual(left.map { $0["id"] as? Int }, news.map { $0["id"] as? Int })
                // A result that is removed is no longer news, and its mark goes with the next one.
                try await phone.call(.delete, "/api/runs/\(latest["id"] as? Int ?? 0)")
                let none = try await self.open(phone, left)
                XCTAssertTrue(none.isEmpty)
                let person = try XCTUnwrap(try again.store.account(named: "Kim")).account
                XCTAssertEqual(try again.store.chats(of: person).opened().ids, [.digest: Set(left.compactMap { $0["id"] as? Int })])
            }
        }
    }

    func testAQuestionIsNewOnceItIsOver() async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let now = Date()
            func ask(_ name: String, _ prompt: String, approve: Bool = true) async throws {
                try await owner.call(.post, "/api/tasks", ["name": name, "prompt": prompt, "provider": provider, "model": "small", "limit": ["tokens": 1_000_000],
                                                           "when": ["frequency": "once", "at": now.timeIntervalSince1970 + 60, "zone": "UTC"]])
                if approve { try await owner.approveTasks() }
            }
            try await ask("Slow", "please wait")
            try await server.runDueTasks(now: now.addingTimeInterval(61))
            var news = try await self.new(owner)
            XCTAssertTrue(news.isEmpty, "it is still being answered")
            await fake.release()
            for _ in 0..<200 where news.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
                news = try await self.new(owner)
            }
            XCTAssertEqual(news.map { $0["name"] as? String }, ["Slow"])
            XCTAssertEqual(news.first?["zone"] as? String, "UTC")
            XCTAssertEqual(news.first?["done"] as? Bool, true)
            let chat = try XCTUnwrap(news.first?["chat"] as? String)

            // Its chat is gone, and so is the news.
            try await owner.call(.delete, "/api/chats/\(chat)", expect: 204)
            news = try await self.new(owner)
            XCTAssertTrue(news.isEmpty)

            // One that wasn't sent has a reason to read, but no chat.
            try await ask("Never approved", "Hello", approve: false)
            try await server.runDueTasks(now: now.addingTimeInterval(62))
            news = try await self.new(owner)
            XCTAssertEqual(news.map { $0["name"] as? String }, ["Never approved"])
            XCTAssertEqual(news.first?["done"] as? Bool, false)
            XCTAssertNil(news.first?["chat"])
            news = try await self.open(owner, news)
            XCTAssertTrue(news.isEmpty)

            // What its person did themselves isn't news: a run tried again, one cancelled before it was sent, and one stopped after that.
            let id = try XCTUnwrap(try server.store.account(named: "Sam")).account.id, first = try XCTUnwrap(try server.store.taskRuns(of: id).first)
            try await owner.call(.post, "/api/task-runs/\(first.id)/retry", ["acceptRepeat": false])
            XCTAssertEqual(try server.store.taskRuns(of: id).first?.retryOf, first.id)
            try await ask("Taken back", "Hello")
            let task = try XCTUnwrap(try server.store.tasks(of: id).first { $0.name == "Taken back" })
            let run = try XCTUnwrap(try server.store.claim(task, for: id, due: now, now: now.addingTimeInterval(63)))
            try await owner.call(.post, "/api/task-runs/\(run)/cancel", [:])
            try server.store.taskBlocked(run, of: task, HomeError.cancelled.localizedDescription, outcome: .cancelled, stops: false)
            try await ask("Stopped", "please wait")
            try await server.runDueTasks(now: now.addingTimeInterval(64))
            let answering = try XCTUnwrap(try server.store.taskRuns(of: id).first)
            XCTAssertEqual(answering.name, "Stopped")
            try await owner.call(.post, "/api/task-runs/\(answering.id)/cancel", [:])
            await fake.release()
            try await Task.sleep(for: .milliseconds(100))
            news = try await self.new(owner)
            XCTAssertTrue(news.isEmpty, "\(news)")
        }
    }

    func testResultsFromBeforeAreNotNew() async throws {
        try await withHome { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await self.digest(kim, server, times: 1)
            let person = try XCTUnwrap(try server.store.account(named: "Kim")).account, chats = try server.store.chats(of: person)
            // As if this home had only now moved to the version that keeps track.
            let later = Int(Date().timeIntervalSince1970) + 30 * 86_400
            try chats.db.locked { try chats.db.execute("UPDATE opened SET value = \(later) WHERE kind = 'since'") }
            let news = try await self.new(kim)
            XCTAssertTrue(news.isEmpty)
        }
    }
}
