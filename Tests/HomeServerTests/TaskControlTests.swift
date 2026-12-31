import ChatCore
import Foundation
import XCTest
@testable import HomeServer

/// Cancelling a run of a scheduled question, and asking for one again.
final class TaskControlTests: HomeTestCase {
    /// A daily task of Kim's, due at this hour, which is worked out inside each test.
    private func withTask(_ prompt: String = "What is on today?",
                          _ body: @escaping (Browser, Browser, HomeServer, FakeProvider, String, UUID, Date) async throws -> Void) async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            // An hour ahead at least, so the clock can't pass it during the test.
            let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            try await kim.call(.post, "/api/tasks", [
                "name": "Morning", "prompt": prompt, "provider": provider, "model": "small", "limit": ["tokens": 1_000_000],
                "when": ["frequency": "daily", "zone": "UTC", "hour": calendar.component(.hour, from: hour), "minute": 0]
            ])
            let id = try XCTUnwrap(try server.store.account(named: "Kim")?.account.id)
            try await body(owner, kim, server, fake, provider, id, hour)
            await fake.release()
        }
    }

    private func runs(_ browser: Browser) async throws -> [[String: Any]] {
        try await browser.object(.get, "/api/tasks")["runs"] as? [[String: Any]] ?? []
    }

    /// Without the test of the model.
    private func asked(_ fake: FakeProvider) async -> Int { await fake.requests.count - 1 }

    func testABlockedRunIsTriedAgainOnceHoweverOftenSomeoneClicks() async throws {
        try await withTask { owner, kim, server, fake, _, id, hour in
            try await server.runDueTasks(now: hour)
            var list = try await self.runs(kim)
            let first = try XCTUnwrap(list.first?["id"] as? Int), retry = "/api/task-runs/\(first)/retry"
            XCTAssertEqual(list.first?["outcome"] as? String, "blocked")
            XCTAssertEqual(list.first?["retry"] as? String, "safe")
            // Still not approved, so asking again sends nothing either, and says so in a new run.
            try await kim.call(.post, retry, ["acceptRepeat": false])
            list = try await self.runs(kim)
            XCTAssertEqual(list.map { $0["outcome"] as? String }, ["blocked", "blocked"])
            let second = try XCTUnwrap(list.first?["id"] as? Int)
            XCTAssertEqual(list.first?["retryOf"] as? Int, first)
            XCTAssertEqual(list.last?["retriedBy"] as? Int, second)
            XCTAssertNil(list.last?["retry"])
            try await kim.approveTasks()
            try await owner.call(.post, "/api/task-runs/\(second)/retry", ["acceptRepeat": true], expect: 404)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<6 { group.addTask { _ = try? await kim.call(.post, "/api/task-runs/\(second)/retry", ["acceptRepeat": false]) } }
            }
            list = try await self.runs(kim)
            XCTAssertEqual(list.map { $0["outcome"] as? String }, ["sent", "blocked", "blocked"])
            let reply = try await kim.finishedReply(in: try XCTUnwrap(list.first?["chat"] as? String))
            XCTAssertEqual(reply["text"] as? String, "Hello there")
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 1)
            // A finished one isn't offered again, and the day's own slot is still to come.
            list = try await self.runs(kim)
            XCTAssertNil(list.first?["retry"])
            try await kim.call(.post, "/api/task-runs/\(list.first?["id"] as? Int ?? 0)/retry", ["acceptRepeat": true], expect: 409)
            try await server.runDueTasks(now: hour.addingTimeInterval(86_400))
            XCTAssertEqual(try server.store.taskRuns(of: id).count, 4)
        }
    }

    func testAnUncertainRunNeedsAPersonToAcceptARepeat() async throws {
        try await withTask { _, kim, server, fake, _, id, hour in
            try await kim.approveTasks()
            let due = try server.store.dueTasks(now: hour)
            _ = try server.store.claim(due[0].task, for: id, due: due[0].due, now: hour)
            // Home stops here and starts again. It never repeats this by itself.
            try server.store.endInterruptedTaskRuns()
            try await server.runDueTasks(now: hour.addingTimeInterval(60))
            var list = try await self.runs(kim), sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            XCTAssertEqual(list.map { $0["outcome"] as? String }, ["unknown"])
            XCTAssertEqual(list.first?["retry"] as? String, "mayRepeat")
            let run = try XCTUnwrap(list.first?["id"] as? Int)
            try await kim.call(.post, "/api/task-runs/\(run)/retry", ["acceptRepeat": false], expect: 409)
            sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            try await kim.call(.post, "/api/task-runs/\(run)/retry", ["acceptRepeat": true])
            list = try await self.runs(kim)
            XCTAssertEqual(list.map { $0["outcome"] as? String }, ["sent", "unknown"], "what isn't known stays visible")
            _ = try await kim.finishedReply(in: try XCTUnwrap(list.first?["chat"] as? String))
            sent = await self.asked(fake)
            XCTAssertEqual(sent, 1)
        }
    }

    func testCancellingBeforeAndDuringTheAnswer() async throws {
        try await withTask("please wait") { owner, kim, server, fake, _, id, hour in
            try await kim.approveTasks()
            let task = try XCTUnwrap(try server.store.tasks(of: id).first)
            // Between the claim and the sending.
            let run = try XCTUnwrap(try server.store.claim(task, for: id, due: hour, now: hour))
            for _ in 0..<2 { try await kim.call(.post, "/api/task-runs/\(run)/cancel", [:]) }
            XCTAssertThrowsError(try server.store.checkNotCancelled(run)) { XCTAssertEqual($0 as? HomeError, .cancelled) }
            try server.store.taskBlocked(run, of: task, HomeError.cancelled.localizedDescription, outcome: .cancelled, stops: false)
            // How it ended is written once.
            try server.store.taskBlocked(run, of: task, "Something else", stops: false)
            _ = try server.store.taskSent(run, chat: UUID())
            var list = try await self.runs(kim)
            XCTAssertEqual(list.first?["outcome"] as? String, "cancelled")
            XCTAssertEqual(list.first?["retry"] as? String, "safe")
            XCTAssertNil(list.first?["chat"])
            // While it is answered.
            try await server.runDueTasks(now: hour.addingTimeInterval(86_400))
            list = try await self.runs(kim)
            XCTAssertEqual(list.first?["canCancel"] as? Bool, true)
            let answering = try XCTUnwrap(list.first?["id"] as? Int)
            try await owner.call(.post, "/api/task-runs/\(answering)/cancel", [:], expect: 404)
            for _ in 0..<2 { try await kim.call(.post, "/api/task-runs/\(answering)/cancel", [:]) }
            await fake.release()
            try await Task.sleep(for: .milliseconds(100))
            list = try await self.runs(kim)
            XCTAssertEqual(list.first?["state"] as? String, "stopped")
            XCTAssertEqual(list.first?["canCancel"] as? Bool, false)
            XCTAssertEqual(list.first?["retry"] as? String, "mayRepeat", "the provider had it")
            // The task itself goes on.
            XCTAssertEqual(try server.store.tasks(of: id).first?.state, .active)
        }
    }

    /// Cancelled after the reply began and before its chat was noted.
    func testACancelThatCrossesTheSendingStillStopsIt() async throws {
        try await withTask { _, kim, server, _, _, id, hour in
            let task = try XCTUnwrap(try server.store.tasks(of: id).first)
            let run = try XCTUnwrap(try server.store.claim(task, for: id, due: hour, now: hour))
            try await kim.call(.post, "/api/task-runs/\(run)/cancel", [:])
            XCTAssertTrue(try server.store.taskSent(run, chat: UUID()), "whoever sent it has to stop the reply")
            XCTAssertEqual(try server.store.taskRun(run, of: id).outcome, .sent)
        }
    }

    func testAPausedOrRemovedTaskIsNotTriedAgain() async throws {
        try await withTask { _, kim, server, fake, provider, id, hour in
            try await server.runDueTasks(now: hour)
            try await kim.approveTasks()
            let run = try XCTUnwrap(try server.store.taskRuns(of: id).first?.id), task = try XCTUnwrap(try server.store.tasks(of: id).first?.id)
            let retry = "/api/task-runs/\(run)/retry"
            for _ in 0..<2 { try await kim.call(.patch, "/api/tasks/\(task)", ["active": false]) }
            try await kim.call(.post, retry, ["acceptRepeat": true], expect: 409)
            for _ in 0..<2 { try await kim.call(.patch, "/api/tasks/\(task)", ["active": true]) }
            // With no room for another reply, nothing is used up.
            for _ in 0..<ReplyCenter.perPerson {
                try await kim.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            }
            try await kim.call(.post, retry, ["acceptRepeat": false], expect: 409)
            XCTAssertEqual(try server.store.taskRuns(of: id).count, 1)
            await server.replies.stopAll(of: id)
            // A home that has tasks turned off neither offers nor does it.
            try self.turnOff(.questions, server)
            let shipped = try HomeServer(folder: self.folder, key: self.key)
            try await shipped.application().test(.router) { client in
                let other = Browser(client)
                try await other.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
                let offered = try await self.runs(other)
                XCTAssertNil(offered.first?["retry"])
                try await other.call(.post, retry, ["acceptRepeat": true], expect: 409)
            }
            try await kim.call(.delete, "/api/tasks/\(task)")
            let list = try await self.runs(kim)
            XCTAssertNil(list.first?["retry"])
            try await kim.call(.post, retry, ["acceptRepeat": true], expect: 409)
            XCTAssertEqual(try server.store.taskRuns(of: id).count, 1)
        }
    }

    /// Runs from before version 14 said how they ended only in words.
    func testOlderRunsKeepTheirMeaning() async throws {
        try await withTask { _, _, server, _, _, id, hour in
            let task = try XCTUnwrap(try server.store.tasks(of: id).first)
            // The words of this build, which are the ones the change looks for.
            _ = try server.store.claim(task, for: id, due: hour, now: hour)
            try server.store.endInterruptedTaskRuns()
            _ = try server.store.dueTasks(now: hour.addingTimeInterval(5.5 * 86_400))
            let rows = [("", "Made up."), (UUID().uuidString, "")]
            try server.store.db.locked {
                for (number, row) in rows.enumerated() {
                    try server.store.db.execute("INSERT INTO task_run(account_id, name, due, started, chat, problem) VALUES (?, 'Old', ?, 1, ?, ?)",
                                                [.text(id.uuidString), .int(number), .text(row.0), .text(row.1)])
                }
                try server.store.db.execute("""
                DROP INDEX task_run_retry; ALTER TABLE task_run DROP COLUMN outcome; ALTER TABLE task_run DROP COLUMN cancelled;
                ALTER TABLE task_run DROP COLUMN retry_of; PRAGMA user_version = 13
                """)
            }
            let opened = try HomeStore(folder: self.folder, key: self.key)
            let outcomes = try opened.taskRuns(of: id).map(\.outcome)
            XCTAssertEqual(outcomes.filter { $0 == .unknown }.count, 1)
            XCTAssertEqual(outcomes.filter { $0 == .missed }.count, 1)
            XCTAssertEqual(outcomes.prefix(2), [.sent, .blocked])
        }
    }
}
