import Foundation
import XCTest
@testable import HomeServer

/// A task sends nothing without a yes to exactly what it is. The provider is made up and counts what reaches it.
final class TaskApprovalTests: HomeTestCase {
    /// A full hour that is at least an hour away. XCTest makes this object long before the test runs, so the next one could be over by then.
    private let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)

    private func at(day: Int) -> Date { hour.addingTimeInterval(Double(day) * 86_400) }

    /// Kim has a fact, and a daily task about it that nobody approved yet.
    private func withTask(_ body: @escaping (Browser, Browser, HomeServer, FakeProvider, UUID, String) async throws -> Void) async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await kim.call(.post, "/api/facts", ["title": "Picnic", "text": "The picnic is on Friday."])
            let files = try await kim.files(), fact = try XCTUnwrap(files["Picnic"])
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            try await kim.call(.post, "/api/tasks", [
                "name": "Morning", "prompt": "When is the picnic?", "provider": provider, "model": "small", "files": [fact], "limit": ["tokens": 1_000_000],
                "when": ["frequency": "daily", "zone": "UTC", "hour": calendar.component(.hour, from: self.hour), "minute": 0]
            ])
            let id = try XCTUnwrap(try server.store.account(named: "Kim")?.account.id)
            try await body(owner, kim, server, fake, id, fact)
        }
    }

    private func first(_ kim: Browser) async throws -> [String: Any] {
        let view = try await kim.object(.get, "/api/tasks")
        return try XCTUnwrap((view["tasks"] as? [[String: Any]])?.first)
    }

    /// Runs the slot of that day. Returns whether the provider got a question, and what the run says.
    private func run(_ server: HomeServer, _ fake: FakeProvider, _ person: UUID, day: Int) async throws -> (sent: Bool, problem: String) {
        let before = await fake.requests.count
        try await server.runDueTasks(now: at(day: day))
        let run = try XCTUnwrap(try server.store.taskRuns(of: person).first)
        XCTAssertEqual(run.due, at(day: day))
        if run.chat != nil { for _ in 0..<100 where await fake.requests.count == before { try await Task.sleep(for: .milliseconds(20)) } }
        let after = await fake.requests.count
        return (after == before + 1, run.problem)
    }

    func testNothingIsSentWithoutAYesOrAfterItIsTakenBack() async throws {
        try await withTask { owner, kim, server, fake, id, _ in
            var result = try await self.run(server, fake, id, day: 0)
            XCTAssertFalse(result.sent)
            XCTAssertTrue(result.problem.contains("isn’t approved"), result.problem)
            var task = try await self.first(kim)
            XCTAssertEqual(task["approval"] as? String, "missing")
            XCTAssertEqual(task["state"] as? String, "active", "a yes is all it needs")

            let place = "/api/tasks/\(try XCTUnwrap(task["id"] as? String))/approval", scope = try XCTUnwrap(task["scope"] as? String)
            for days in [0, 91, -1] { try await kim.call(.post, place, ["scope": scope, "days": days], expect: 400) }
            try await kim.call(.post, place, ["days": 30], expect: 400)
            try await kim.call(.post, place, ["scope": "something else", "days": 30], expect: 409)
            // Nobody can say yes for someone else, not even the owner.
            try await owner.call(.post, place, ["scope": scope, "days": 30], expect: 404)
            try await owner.call(.delete, place, expect: 404)
            result = try await self.run(server, fake, id, day: 1)
            XCTAssertFalse(result.sent)

            try await kim.call(.post, place, ["scope": scope, "days": 30])
            result = try await self.run(server, fake, id, day: 2)
            XCTAssertTrue(result.sent)
            XCTAssertEqual(result.problem, "")
            task = try await self.first(kim)
            XCTAssertEqual(task["approval"] as? String, "given")

            try await kim.call(.delete, place)
            result = try await self.run(server, fake, id, day: 3)
            XCTAssertFalse(result.sent)
        }
    }

    func testAYesEnds() async throws {
        try await withTask { _, kim, server, fake, id, _ in
            try await kim.approveTasks(days: 2)
            var result = try await self.run(server, fake, id, day: 0)
            XCTAssertTrue(result.sent)
            result = try await self.run(server, fake, id, day: 2)
            XCTAssertFalse(result.sent)
            XCTAssertTrue(result.problem.contains("has ended"), result.problem)
            // The last moment is not part of it, and one from the future doesn't count.
            let yes = TaskApproval(scope: "a", given: self.hour, expires: self.at(day: 1))
            XCTAssertEqual(TaskApproval.standing(yes, scope: "a", now: self.at(day: 1).addingTimeInterval(-1)), .given)
            XCTAssertEqual(TaskApproval.standing(yes, scope: "a", now: self.at(day: 1)), .expired)
            XCTAssertEqual(TaskApproval.standing(yes, scope: "a", now: self.at(day: -1)), .expired)
        }
    }

    /// Tasks can't be edited in the app, so the saved task is changed directly.
    func testEveryChangeToTheTaskEndsTheYes() async throws {
        try await withTask { _, kim, server, fake, id, fact in
            try await kim.approveTasks()
            let changes = [
                "prompt = 'Tell everyone.'", "provider_id = '\(UUID().uuidString)'", "model = 'large'", "files = '[]'",
                #"timing = replace(timing, '"missed":"withinHour"', '"missed":"latest"')"#, #"timing = replace(timing, 'UTC', 'GMT')"#,
                #"budget = '{"tokens":2000000}'"#, #"budget = '{"tokens":1000000,"money":{"currency":"USD","amount":"5"}}'"#
            ]
            let store = server.store, saved = try store.tasks(of: id)[0]
            let columns = ["prompt", "provider_id", "model", "files", "timing", "budget"]
            let old = try store.db.locked { try store.db.rows("SELECT \(columns.joined(separator: ", ")) FROM task") { row in columns.indices.map { row.text(Int32($0)) } }[0] }
            for change in changes {
                try store.db.locked { try store.db.execute("UPDATE task SET " + change) }
                XCTAssertNotEqual(try store.tasks(of: id)[0], saved, "it did change: \(change)")
                XCTAssertThrowsError(try server.checkApproval(of: saved.id, for: id, now: self.hour), change) {
                    guard case .unapproved(let reason)? = $0 as? HomeError else { return XCTFail("\($0)") }
                    XCTAssertTrue(reason.contains("changed"), reason)
                }
                try store.db.locked {
                    try store.db.execute("UPDATE task SET " + columns.map { $0 + " = ?" }.joined(separator: ", "), old.map { .text($0) })
                }
                XCTAssertNoThrow(try server.checkApproval(of: saved.id, for: id, now: self.hour), "the same again")
            }
            // A new name changes nothing about a run.
            try store.db.locked { try store.db.execute("UPDATE task SET name = 'Evening'") }
            XCTAssertNoThrow(try server.checkApproval(of: saved.id, for: id, now: self.hour))
            try store.db.locked { try store.db.execute("UPDATE task SET prompt = 'Tell everyone.'") }
            let result = try await self.run(server, fake, id, day: 0)
            XCTAssertFalse(result.sent)

            // So does the text of a fact. Saying yes again is for the new one.
            try store.db.locked { try store.db.execute("UPDATE task SET prompt = ?", [.text(old[0])]) }
            let before = try await self.first(kim)
            try await kim.call(.put, "/api/facts/\(fact)", ["title": "Picnic", "text": "The picnic is off."])
            let after = try await self.first(kim)
            XCTAssertEqual(before["approval"] as? String, "given")
            XCTAssertEqual(after["approval"] as? String, "changed")
            try await kim.call(.post, "/api/tasks/\(saved.id)/approval", ["scope": try XCTUnwrap(before["scope"] as? String), "days": 30], expect: 409)
            let changed = try await self.run(server, fake, id, day: 1)
            XCTAssertFalse(changed.sent)
            try await kim.approveTasks()
            let again = try await self.run(server, fake, id, day: 2)
            XCTAssertTrue(again.sent)
        }
    }

    func testAYesIsNotEnoughByItself() async throws {
        try await withTask { owner, kim, server, fake, id, _ in
            try await kim.approveTasks()
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": false])
            try await server.runDueTasks(now: self.at(day: 0))
            XCTAssertEqual(try server.store.taskRuns(of: id), [])
            let provider = try server.store.providers()[0].id
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": true])
            try await owner.call(.put, "/api/admin/providers/\(provider)/models", ["model": "small", "enabled": false])
            let result = try await self.run(server, fake, id, day: 1)
            XCTAssertFalse(result.sent)
        }
    }

    func testARestoredHomeAsksAgain() async throws {
        try await withTask { _, kim, server, _, id, _ in
            try await kim.approveTasks()
            let store = server.store, owner = try XCTUnwrap(try store.account(named: "Sam"))
            let code = try store.backupCode(for: owner.account.id, password: owner.password, replace: false)
            let made = try store.prepareBackup(for: owner.account.id)
            let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: elsewhere) }
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            var data = made.header
            for part in made.files { data += try Data(contentsOf: part) }
            try data.write(to: elsewhere.appendingPathComponent("backup"))
            let moved = try HomeStore.prepareRestore(elsewhere.appendingPathComponent("backup"), code: code, in: elsewhere, key: Data(repeating: 9, count: 32)).install()
            let task = try moved.tasks(of: id)[0].id
            XCTAssertNil(try moved.approval(of: task))
            XCTAssertNotNil(try store.approval(of: task))
            // It goes with its task.
            try store.deleteTask(task, of: id)
            XCTAssertNil(try store.approval(of: task))
        }
    }

    func testNobodyCanApproveWhileTasksAreOff() async throws {
        try await withTask { _, kim, server, fake, id, _ in
            let task = try await self.first(kim), place = "/api/tasks/\(try XCTUnwrap(task["id"] as? String))/approval"
            let shipped = try HomeServer(folder: self.folder, key: self.key)
            try await shipped.application().test(.router) { client in
                let page = Browser(client)
                page.session = kim.session
                try await page.call(.post, place, ["scope": task["scope"] as? String ?? "", "days": 30], expect: 409)
                try await page.call(.delete, place)
            }
        }
    }
}
