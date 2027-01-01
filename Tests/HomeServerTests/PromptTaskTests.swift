import ChatCore
import Foundation
import XCTest
@testable import HomeServer

/// Scheduled questions against a made-up provider.
final class PromptTaskTests: HomeTestCase {
    /// The next full hour, fixed for the whole test.
    private let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600)

    private func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }

    /// Daily, first due at `at(1)`.
    private func daily() -> [String: Any] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return ["frequency": "daily", "zone": "UTC", "hour": calendar.component(.hour, from: at(1)), "minute": 0]
    }

    private func form(_ provider: String, _ change: [String: Any] = [:]) -> [String: Any] {
        ["name": "Morning", "prompt": "What is on today?", "provider": provider, "model": "small", "when": daily(), "limit": ["tokens": 1_000_000]].merging(change) { $1 }
    }

    /// Runs with a member who has one task and a model that has answered.
    private func withTask(_ body: @escaping (Browser, Browser, HomeServer, FakeProvider, String, UUID) async throws -> Void) async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await kim.call(.post, "/api/tasks", self.form(provider))
            try await kim.approveTasks()
            let id = try XCTUnwrap(try server.store.account(named: "Kim")?.account.id)
            try await body(owner, kim, server, fake, provider, id)
        }
    }

    /// Questions the provider got, without the test of the model.
    private func asked(_ fake: FakeProvider) async -> Int { await fake.requests.count - 1 }

    func testItRunsOnceWithNoPageOpenAndLeavesAChat() async throws {
        try await withTask { owner, kim, server, fake, _, id in
            let session = kim.session
            try await kim.call(.delete, "/api/session", expect: 204)
            try await server.runDueTasks(now: self.at(0.9))
            var sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            for hours in [1, 1, 1.1, 1.9] { try await server.runDueTasks(now: self.at(hours)) }
            kim.session = session
            try await kim.call(.get, "/api/tasks", expect: 401)
            kim.session = nil
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let view = try await kim.object(.get, "/api/tasks")
            let run = try XCTUnwrap((view["runs"] as? [[String: Any]])?.first)
            let chat = try XCTUnwrap(run["chat"] as? String)
            let reply = try await kim.finishedReply(in: chat)
            XCTAssertEqual(reply["text"] as? String, "Hello there")
            sent = await self.asked(fake)
            XCTAssertEqual(sent, 1)
            let requests = await fake.requests, request = try XCTUnwrap(requests.last)
            XCTAssertTrue(request.contains("What is on today?") && request.contains(#""model":"small""#), request)
            // It counts as the person's own use, and nobody else sees it.
            XCTAssertEqual(try server.store.usage(of: id).used, Usage(messages: 1, input: 11, output: 2))
            let others = try await owner.object(.get, "/api/tasks")
            for part in ["tasks", "runs"] { XCTAssertEqual((others[part] as? [Any])?.count, 0) }
            try await server.runDueTasks(now: self.at(25))
            XCTAssertEqual(try server.store.taskRuns(of: id).map(\.due), [self.at(25), self.at(1)])
        }
    }

    func testNothingRunsWhileItIsOff() async throws {
        try await withTask { _, _, server, fake, provider, id in
            try self.turnOff(.questions, server)
            // Opened again, the way the app does.
            let shipped = try HomeServer(folder: self.folder, key: self.key)
            XCTAssertFalse(shipped.runsPromptTasks)
            try await shipped.runDueTasks(now: self.at(1))
            XCTAssertEqual(try shipped.store.taskRuns(of: id), [])
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            try await shipped.application().test(.router) { client in
                let kim = Browser(client)
                try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
                let view = try await kim.object(.get, "/api/tasks")
                XCTAssertEqual(view["available"] as? Bool, false)
                try await kim.call(.post, "/api/tasks", self.form(provider), expect: 409)
                let task = try XCTUnwrap(try shipped.store.tasks(of: id).first?.id)
                try await kim.call(.patch, "/api/tasks/\(task)", ["active": false])
                try await kim.call(.patch, "/api/tasks/\(task)", ["active": true], expect: 409)
                try await kim.call(.delete, "/api/tasks/\(task)")
            }
        }
    }

    // MARK: Turned off while a question is being sent

    /// Turns the feature off through a connection of its own, as soon as `ready` says so. For use in the clock, which is read at every step.
    private func turningOff(_ server: HomeServer, at date: Date, when ready: @escaping @Sendable (HomeStore) throws -> Bool) throws -> @Sendable () -> Date {
        let other = try HomeStore(folder: folder, key: key), owner = try XCTUnwrap(try server.store.people().first { $0.role == .owner }).id
        return {
            if (try? ready(other)) == true { try? other.turn([.questions: false], by: owner) }
            return date
        }
    }

    func testARunThatIsBeingPreparedIsNotSentAfterTheyAreTurnedOff() async throws {
        try await withTask { owner, kim, server, fake, _, id in
            try await server.runDueTasks(clock: try self.turningOff(server, at: self.at(1)) { try !$0.taskRuns(of: id).isEmpty })
            XCTAssertFalse(server.runsPromptTasks)
            var sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            // Its slot is free and the task as it was, so it can still run in this hour.
            XCTAssertEqual(try server.store.taskRuns(of: id), [])
            XCTAssertEqual(try server.store.tasks(of: id).map(\.state), [.active])
            try await owner.call(.put, "/api/admin/features", ["questions": true])
            try await server.runDueTasks(now: self.at(1.1))
            let chat = try XCTUnwrap(try XCTUnwrap(try server.store.taskRuns(of: id).first).chat)
            _ = try await kim.finishedReply(in: chat.uuidString)
            sent = await self.asked(fake)
            XCTAssertEqual(sent, 1)
        }
    }

    func testARunWhoseChatIsBeingSavedIsNotSentAfterTheyAreTurnedOff() async throws {
        try await withTask { _, kim, server, fake, _, id in
            let task = try XCTUnwrap(try server.store.tasks(of: id).first?.id), date = self.at(1)
            // The booking is the last thing that is checked before the chat is saved.
            try await server.runDueTasks(clock: try self.turningOff(server, at: date) { store in
                try store.db.locked { try store.used(byTask: task, of: id, now: date).messages } == 1
            })
            let chat = try XCTUnwrap(try XCTUnwrap(try server.store.taskRuns(of: id).first).chat), reply = try await kim.finishedReply(in: chat.uuidString)
            XCTAssertFalse(server.runsPromptTasks)
            XCTAssertEqual(reply["state"] as? String, "failed")
            XCTAssertTrue((reply["note"] as? String)?.contains("turned off") == true, "\(reply)")
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            XCTAssertEqual(try server.store.db.locked { try server.store.used(byTask: task, of: id, now: date).messages }, 0)
        }
    }

    func testARetryIsNotSentAfterTheyAreTurnedOff() async throws {
        try await withTask { _, kim, server, fake, _, id in
            let task = try XCTUnwrap(try server.store.tasks(of: id).first?.id)
            try await kim.call(.delete, "/api/tasks/\(task)/approval")
            try await server.runDueTasks(now: self.at(1))
            try await kim.approveTasks()
            let old = try XCTUnwrap(try server.store.taskRuns(of: id).first)
            do {
                try await server.runAgain(old, for: id, clock: try self.turningOff(server, at: Date()) { try $0.taskRuns(of: id).count == 2 })
                XCTFail("It was sent.")
            } catch { XCTAssertEqual(error as? HomeError, .questionsOff) }
            XCTAssertEqual(try server.store.taskRuns(of: id).map(\.id), [old.id], "it can be asked for again")
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
        }
    }

    /// What has already left is not taken back.
    func testAnAnswerOnItsWayStillArrivesAfterTheyAreTurnedOff() async throws {
        try await withTask { owner, kim, server, fake, provider, id in
            let task = try XCTUnwrap(try server.store.tasks(of: id).first?.id)
            try await kim.call(.delete, "/api/tasks/\(task)")
            try await kim.call(.post, "/api/tasks", self.form(provider, ["prompt": "please wait"]))
            try await kim.approveTasks()
            try await server.runDueTasks(now: self.at(1))
            for _ in 0..<250 where await self.asked(fake) < 1 { try await Task.sleep(for: .milliseconds(20)) }
            try await owner.call(.put, "/api/admin/features", ["questions": false])
            await fake.release()
            let chat = try XCTUnwrap(try XCTUnwrap(try server.store.taskRuns(of: id).first).chat), reply = try await kim.finishedReply(in: chat.uuidString)
            XCTAssertEqual(reply["state"] as? String, "done")
        }
    }

    func testAModelThatCannotBeUsedBlocksARun() async throws {
        for (change, word) in [("off", "turned off"), ("removed", "removed"), ("newKey", "hasn’t answered"), ("lost", "didn’t work last time")] {
            try await withTask { owner, kim, server, fake, provider, id in
                let id2 = try XCTUnwrap(UUID(uuidString: provider)), saved = try server.store.provider(id2)
                // Another model works, and must not be used instead.
                try await owner.call(.put, "/api/admin/providers/\(provider)/models", ["model": "large", "enabled": true])
                try server.store.record(.replied, for: "large", of: saved)
                switch change {
                case "off": try await owner.call(.put, "/api/admin/providers/\(provider)/models", ["model": "small", "enabled": false])
                case "removed": try await owner.call(.delete, "/api/admin/providers/\(provider)", expect: 204)
                case "newKey": try server.store.replace(saved, with: Provider(id: id2, name: saved.name, kind: saved.kind, address: saved.address, key: "another-synthetic-key"))
                default: try server.store.record(.testFailed(.model), for: "small", of: saved)
                }
                for hours in [1, 1.1, 25] { try await server.runDueTasks(now: self.at(hours)) }
                let runs = try server.store.taskRuns(of: id)
                XCTAssertEqual(runs.count, 1, "it says so once and stops")
                XCTAssertTrue(runs[0].problem.contains(word), runs[0].problem)
                XCTAssertNil(runs[0].chat)
                XCTAssertEqual(try server.store.tasks(of: id)[0].state, .failed)
                XCTAssertEqual(try server.store.usage(of: id).used, Usage())
                let sent = await self.asked(fake)
                XCTAssertEqual(sent, 0)
                let chats = try await kim.call(.get, "/api/chats") as? [Any]
                XCTAssertEqual(chats?.count, 0)
            }
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testAccessLimitsAndFilesAreCheckedAtTheTime() async throws {
        try await withTask { owner, kim, server, fake, provider, id in
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": false])
            try await server.runDueTasks(now: self.at(1))
            XCTAssertEqual(try server.store.taskRuns(of: id), [])
            XCTAssertNil(try server.store.tasks(of: id)[0].processed)
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": true])
            kim.session = nil
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])

            // Over the limit nothing is sent, and the next slot is tried again.
            try await owner.call(.put, "/api/admin/people/\(id)/limit", ["tokens": 5])
            try await server.runDueTasks(now: self.at(1.2))
            var runs = try server.store.taskRuns(of: id)
            XCTAssertEqual(runs.map(\.problem), [HomeError.monthlyLimit.localizedDescription])
            XCTAssertEqual(try server.store.tasks(of: id)[0].state, .active)
            try await owner.call(.put, "/api/admin/people/\(id)/limit", [:])
            try await kim.call(.delete, "/api/tasks/\(try server.store.tasks(of: id)[0].id)")

            // A file that was part of the task and is gone.
            try await kim.add("Week.txt", Data("The picnic is on Friday.".utf8))
            let files = try await kim.files()
            let file = try XCTUnwrap(files["Week.txt"])
            try await owner.call(.post, "/api/tasks", self.form(provider, ["files": [file]]), expect: 404)
            try await kim.call(.post, "/api/tasks", self.form(provider, ["prompt": "When is the picnic?", "files": [file]]))
            try await kim.approveTasks()
            try await kim.call(.delete, "/api/files/\(file)")
            try await server.runDueTasks(now: self.at(1))
            runs = try server.store.taskRuns(of: id)
            XCTAssertEqual(runs.count, 2)
            XCTAssertFalse(runs[0].problem.isEmpty)
            XCTAssertEqual(try server.store.tasks(of: id)[0].state, .failed)
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
        }
    }

    func testACrashWhileSendingIsNotRepeated() async throws {
        try await withTask { _, _, server, fake, _, id in
            let due = try server.store.dueTasks(now: self.at(1))
            let run = try server.store.claim(due[0].task, for: id, due: due[0].due, now: self.at(1))
            XCTAssertNotNil(run)
            XCTAssertNil(try server.store.claim(due[0].task, for: id, due: due[0].due, now: self.at(1)), "only one may send")
            // Home stops here and starts again.
            let next = try HomeServer(folder: self.folder, key: self.key, features: [.questions])
            try next.store.endInterruptedTaskRuns()
            try await next.runDueTasks(now: self.at(1.1))
            let runs = try next.store.taskRuns(of: id)
            XCTAssertEqual(runs.count, 1)
            XCTAssertTrue(runs[0].problem.contains("wasn’t sent again"))
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0)
            XCTAssertEqual(try next.store.tasks(of: id)[0].next(now: self.at(1.1)), self.at(25))
        }
    }

    func testTwoServersSendOneRun() async throws {
        try await withTask { _, _, server, fake, _, id in
            let other = try HomeServer(folder: self.folder, key: self.key, features: [.questions])
            await withTaskGroup(of: Void.self) { group in
                for number in 0..<8 { group.addTask { try? await (number % 2 == 0 ? server : other).runDueTasks(now: self.at(1)) } }
            }
            XCTAssertEqual(try server.store.taskRuns(of: id).count, 1)
            for _ in 0..<100 where await self.asked(fake) < 1 { try await Task.sleep(for: .milliseconds(20)) }
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 1)
        }
    }

    func testAFullDeskWaitsAndAStoppedTaskDoesNotRun() async throws {
        try await withTask { _, kim, server, fake, provider, id in
            for _ in 0..<ReplyCenter.perPerson {
                try await kim.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            }
            try await server.runDueTasks(now: self.at(1))
            XCTAssertEqual(try server.store.taskRuns(of: id), [], "the slot is given back")
            await server.replies.stopAll(of: id)
            let task = try XCTUnwrap(try server.store.tasks(of: id).first)
            XCTAssertEqual(task.next(now: self.at(1.1)), self.at(1))
            // Stopped between the claim and the sending.
            let run = try server.store.claim(task, for: id, due: self.at(1), now: self.at(1.1))
            XCTAssertNotNil(run)
            try await kim.call(.patch, "/api/tasks/\(task.id)", ["active": false])
            XCTAssertThrowsError(try server.store.checkStillWanted(task, for: id, again: false))
            try await server.runDueTasks(now: self.at(25))
            XCTAssertEqual(try server.store.taskRuns(of: id).count, 1)
            await fake.release()
        }
    }

    func testWhatATaskMayBe() async throws {
        try await withTask { owner, kim, server, fake, provider, id in
            for wrong in [["name": ""], ["prompt": " "], ["prompt": String(repeating: "a", count: 32_001)], ["model": "large"],
                          ["when": ["frequency": "daily", "zone": "Nowhere", "hour": 8, "minute": 0]]] as [[String: Any]] {
                let status = wrong["model"] == nil ? 400 : 404
                try await kim.call(.post, "/api/tasks", self.form(provider, wrong), expect: status)
            }
            // The demo isn't a model, so it can't be scheduled either.
            try await kim.call(.post, "/api/tasks", self.form(Demo.id.uuidString, ["model": Demo.model]), expect: 404)
            let task = try XCTUnwrap(try server.store.tasks(of: id).first?.id)
            try await owner.call(.patch, "/api/tasks/\(task)", ["active": false], expect: 404)
            try await owner.call(.delete, "/api/tasks/\(task)", expect: 404)
            for _ in 0..<19 { try await kim.call(.post, "/api/tasks", self.form(provider)) }
            try await kim.call(.post, "/api/tasks", self.form(provider), expect: 409)
            let sent = await self.asked(fake)
            XCTAssertEqual(sent, 0, "making a task sends nothing")
        }
    }

    func testEachRunSaysHowItEndedAndWhereItCameFrom() async throws {
        try await withTask { owner, kim, server, fake, provider, id in
            func runs(_ browser: Browser) async throws -> [[String: Any]] {
                let view = try await browser.object(.get, "/api/tasks")
                return try XCTUnwrap(view["runs"] as? [[String: Any]])
            }
            func latest() async throws -> [String: Any] {
                let all = try await runs(kim)
                return try XCTUnwrap(all.first)
            }
            func ended() async throws -> [String: Any] {
                for _ in 0..<200 {
                    let run = try await latest()
                    if run["status"] as? String != "running" { return run }
                    try await Task.sleep(for: .milliseconds(20))
                }
                return try await latest()
            }
            /// Starts from no tasks, and runs one at its first slot.
            func ask(_ prompt: String, _ change: [String: Any] = [:]) async throws {
                for task in try server.store.tasks(of: id) { try await kim.call(.delete, "/api/tasks/\(task.id)") }
                try await kim.call(.post, "/api/tasks", self.form(provider, ["prompt": prompt].merging(change) { $1 }))
                try await kim.approveTasks()
                try await server.runDueTasks(now: self.at(1))
            }
            try await kim.add("Week.txt", Data("The picnic is on Friday.".utf8))
            let files = try await kim.files(), file = try XCTUnwrap(files["Week.txt"])

            try await ask("When is the picnic?", ["files": [file]])
            var run = try await ended()
            XCTAssertEqual(run["status"] as? String, "done")
            XCTAssertEqual(run["problem"] as? String, "")
            var source = try XCTUnwrap(run["source"] as? [String: Any])
            XCTAssertEqual([source["provider"] as? String, source["model"] as? String], ["Fake", "small"])
            XCTAssertEqual(source["files"] as? [String], ["Week.txt"])
            XCTAssertEqual(run["zone"] as? String, "UTC", "its question's, so both lists can show the same time")

            // Its file is gone, so nothing is sent. The task is still there to say what it was about.
            for task in try server.store.tasks(of: id) { try await kim.call(.delete, "/api/tasks/\(task.id)") }
            try await kim.call(.post, "/api/tasks", self.form(provider, ["files": [file]]))
            try await kim.approveTasks()
            try await kim.call(.delete, "/api/files/\(file)")
            try await server.runDueTasks(now: self.at(1))
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "skipped")
            XCTAssertNil(run["chat"])
            source = try XCTUnwrap(run["source"] as? [String: Any])
            XCTAssertEqual(source["files"] as? [String], [])
            XCTAssertEqual(source["missing"] as? Int, 1)
            XCTAssertNotEqual(run["problem"] as? String, "")
            XCTAssertEqual(run["zone"] as? String, "UTC", "also when nothing was sent")
            let first = try await runs(kim)
            XCTAssertNil(first.last?["zone"], "the question of the first run is gone, and its zone with it")
            XCTAssertNotNil(first.last?["due"])

            // The provider's connection ends early. The reason is Home's, not the provider's.
            try await ask("please drop")
            run = try await ended()
            XCTAssertEqual(run["status"] as? String, "failed")
            XCTAssertNotEqual(run["problem"] as? String, "")
            XCTAssertNotNil(run["chat"])
            XCTAssertFalse(kim.received.contains(secret))

            try await ask("please wait")
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "running")
            let chat = try XCTUnwrap(run["chat"] as? String)
            try await kim.call(.post, "/api/chats/\(chat)/stop", [:], expect: 204)
            run = try await ended()
            XCTAssertEqual(run["status"] as? String, "stopped")
            await fake.release()
            try await kim.call(.delete, "/api/chats/\(chat)", expect: 204)
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "deleted")
            XCTAssertNil(run["chat"])

            // Home stopped while it was sending.
            try await ask("Never sent", ["name": "Later"])
            let task = try XCTUnwrap(try server.store.tasks(of: id).first)
            XCTAssertNotNil(try server.store.claim(task, for: id, due: self.at(25), now: self.at(25)))
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "running")
            try server.store.endInterruptedTaskRuns()
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "uncertain")

            // Taken back before it was sent.
            try await ask("Never sent", ["name": "Taken back"])
            let second = try XCTUnwrap(try server.store.tasks(of: id).first { $0.name == "Taken back" })
            let next = try XCTUnwrap(try server.store.claim(second, for: id, due: self.at(26), now: self.at(26)))
            try await kim.call(.post, "/api/task-runs/\(next)/cancel", [:])
            try server.store.taskBlocked(next, of: second, HomeError.cancelled.localizedDescription, outcome: .cancelled, stops: false)
            run = try await latest()
            XCTAssertEqual(run["status"] as? String, "cancelled")
            XCTAssertNil(run["chat"])

            let others = try await runs(owner)
            XCTAssertTrue(others.isEmpty)
            for word in ["picnic", "Week.txt", "Never sent"] { XCTAssertFalse(owner.received.contains(word), word) }
        }
    }

    func testARestoredHomeStartsWithTasksPaused() async throws {
        try await withTask { _, _, server, _, _, id in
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
            XCTAssertEqual(try moved.tasks(of: id).map(\.state), [.paused])
            XCTAssertEqual(try store.tasks(of: id).map(\.state), [.active])
        }
    }
}
