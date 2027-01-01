import ChatCore
import Foundation
import XCTest
@testable import HomeServer

/// A task's own limit next to its person's limit. Prices and use are made up, and so is the provider.
final class TaskBudgetTests: HomeTestCase {
    private let provider = Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "https://example.com/v1")!, key: secret)
    private let now = Date()

    private func home() throws -> (store: HomeStore, person: Account) {
        let store = try HomeStore(folder: folder, key: key)
        return (store, try store.createOwner(name: "Sam", password: PasswordHash("correct horse battery")))
    }

    private func add(_ store: HomeStore, _ person: UUID, _ tokens: Int, _ amount: String? = nil, _ currency: String = "USD") throws -> PromptTask {
        let known = Set(try store.tasks(of: person).map(\.id))
        try store.addTask("Morning", prompt: "What is on today?", provider: provider, model: "small", files: [],
                          timing: Recurrence(rule: .daily(hour: 8, minute: 0), zoneID: "UTC", missed: .withinHour),
                          budget: try .checked(tokens: tokens, currency: amount == nil ? nil : currency, amount: amount), for: person, now: now)
        return try XCTUnwrap(try store.tasks(of: person).first { !known.contains($0.id) })
    }

    /// Books a question of 100 tokens.
    private func book(_ store: HomeStore, _ person: UUID, _ task: PromptTask?, output: Int = 1000, now: Date? = nil) throws -> ReplyBill.Booking {
        try store.reserve(for: person, provider: provider, model: "small", bytes: 300, output: output, task: task, now: now ?? self.now)
    }

    private func price(_ store: HomeStore, _ person: Account, _ input: String, _ output: String, _ currency: String = "USD") throws {
        try store.setRate(.checked(currency: currency, input: input, output: output, source: "made up"), for: "small", of: provider, by: person)
    }

    func testCompetingTasksCannotUseTheSameTokens() throws {
        let (store, person) = try home()
        let other = try HomeStore(folder: folder, key: key)
        try store.setLimit(3000, of: person.id, by: person.id)
        let tasks = [try add(store, person.id, 50_000), try add(store, person.id, 1500)]
        let lock = NSLock()
        var kept: [(task: Int, booking: ReplyBill.Booking)] = []
        DispatchQueue.concurrentPerform(iterations: 40) { number in
            // Two stores on one file, two tasks, and the person's own messages.
            let task = number % 3
            if let booking = try? book(number % 2 == 0 ? store : other, person.id, task == 2 ? nil : tasks[task]) { lock.withLock { kept.append((task, booking)) } }
        }
        func booked(_ found: [(task: Int, booking: ReplyBill.Booking)]) -> Int { found.reduce(0) { $0 + 100 + $1.booking.output } }
        XCTAssertLessThanOrEqual(booked(kept), 3000)
        XCTAssertGreaterThan(booked(kept), 3000 - 100 - HomeStore.shortestReply, "nothing is refused while there is room")
        XCTAssertLessThanOrEqual(booked(kept.filter { $0.task == 1 }), 1500)
        XCTAssertEqual(try store.usage(of: person.id, now: now).used.total, booked(kept))
        for (index, task) in tasks.enumerated() {
            XCTAssertEqual(try store.spending(of: task, person: person.id, now: now).used.total, booked(kept.filter { $0.task == index }))
        }
    }

    func testTheSmallerLimitDecides() throws {
        let (store, person) = try home()
        let task = try add(store, person.id, 700)
        XCTAssertEqual(try book(store, person.id, task).output, 600, "the task's own")
        XCTAssertThrowsError(try book(store, person.id, task)) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
        XCTAssertEqual(try book(store, person.id, nil).output, 1000, "it doesn't hold back the person")
        try store.setLimit(2300, of: person.id, by: person.id)
        let large = try add(store, person.id, 50_000)
        XCTAssertEqual(try book(store, person.id, large).output, 400, "the person's")
        XCTAssertThrowsError(try book(store, person.id, large)) { XCTAssertEqual($0 as? HomeError, .monthlyLimit) }
        // Refusals leave nothing behind.
        XCTAssertEqual(try store.usage(of: person.id, now: now).used.messages, 3)
        // Both start again with the month.
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: HomeStore.month(of: now)))
        XCTAssertEqual(try book(store, person.id, task, now: next).output, 600)
    }

    func testALimitInMoney() throws {
        let (store, person) = try home()
        try price(store, person, "10", "20")
        // The question costs 0.001. What is left for the reply buys 450 tokens.
        let task = try add(store, person.id, 50_000, "0.01")
        XCTAssertEqual(try book(store, person.id, task).output, 450)
        XCTAssertThrowsError(try book(store, person.id, task)) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
        let spent = try store.spending(of: task, person: person.id, now: now)
        XCTAssertEqual(Cost(spent.used, at: try XCTUnwrap(spent.rate)).atMost, "0.01")
        // A price that goes up counts for what was used before, too.
        let second = try add(store, person.id, 50_000, "0.05")
        XCTAssertEqual(try book(store, person.id, second).output, 1000)
        try price(store, person, "10", "50")
        XCTAssertThrowsError(try book(store, person.id, second)) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
        // Free is a price. Nothing at all is a limit.
        try price(store, person, "0", "0")
        XCTAssertEqual(try book(store, person.id, try add(store, person.id, 50_000, "0")).output, 1000)
        try price(store, person, "0.000001", "0")
        XCTAssertThrowsError(try book(store, person.id, try add(store, person.id, 50_000, "0"))) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
    }

    func testAnUnknownCostIsNotZero() throws {
        let (store, person) = try home()
        let task = try add(store, person.id, 50_000, "5")
        XCTAssertThrowsError(try book(store, person.id, task)) { XCTAssertEqual($0 as? HomeError, .unknownTaskCost) }
        try price(store, person, "1", "2", "EUR")
        XCTAssertThrowsError(try book(store, person.id, task), "another currency") { XCTAssertEqual($0 as? HomeError, .unknownTaskCost) }
        XCTAssertEqual(try store.usage(of: person.id, now: now).used, Usage())
        try price(store, person, "1", "2")
        XCTAssertEqual(try book(store, person.id, task).output, 1000)
        // With tokens alone, no price is needed.
        try store.setRate(nil, for: "small", of: provider, by: person)
        XCTAssertEqual(try book(store, person.id, try add(store, person.id, 50_000)).output, 1000)
    }

    func testAnInterruptedReplyKeepsItsBooking() throws {
        let (store, person) = try home()
        try price(store, person, "10", "20")
        let task = try add(store, person.id, 1400, "0.03")
        let first = try book(store, person.id, task)
        // Home stops, and starts again.
        let again = try HomeStore(folder: folder, key: key)
        XCTAssertThrowsError(try book(again, person.id, task)) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
        try again.settle(first.entry, .served(TokenUsage(), bytes: 30, .brokenOff))
        XCTAssertThrowsError(try book(again, person.id, task)) { XCTAssertEqual($0 as? HomeError, .taskLimit) }
        // A final count, or a request that was never served, gives the rest back.
        try again.settle(first.entry, .served(TokenUsage(input: 100, output: 50), bytes: 30, .complete))
        let second = try book(again, person.id, task)
        XCTAssertEqual(second.output, 1000)
        try again.settle(second.entry, .notServed)
        XCTAssertEqual(try again.spending(of: task, person: person.id, now: now).used, Usage(messages: 1, input: 100, output: 50))
    }

    // MARK: Through the server

    /// A full hour that is at least an hour away. XCTest makes this object long before the test runs, so the next one could be over by then.
    private let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 3600).rounded(.up) * 3600 + 3600)

    private func form(_ provider: String, _ limit: [String: Any]?, _ prompt: String = "What is on today?") -> [String: Any] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var form: [String: Any] = ["name": "Morning", "prompt": prompt, "provider": provider, "model": "small",
                                   "when": ["frequency": "daily", "zone": "UTC", "hour": calendar.component(.hour, from: hour), "minute": 0]]
        form["limit"] = limit
        return form
    }

    func testOnlyWhatFitsIsSent() async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            for wrong in [nil, [:], ["tokens": 0], ["tokens": -5], ["tokens": 1_000, "amount": "1"], ["tokens": 1_000, "currency": "USD"],
                          ["tokens": 1_000, "currency": "USD", "amount": "-1"], ["tokens": 1_000, "currency": "Dollars", "amount": "1"]] as [[String: Any]?] {
                try await owner.call(.post, "/api/tasks", self.form(provider, wrong), expect: 400)
            }
            let money: [String: Any] = ["tokens": 100_000, "currency": "usd", "amount": "1.50"]
            try await owner.call(.post, "/api/tasks", self.form(provider, money), expect: 409)
            let rates = "/api/admin/providers/\(provider)/rates"
            try await owner.call(.put, rates, ["model": "small", "rate": ["currency": "USD", "input": "1", "output": "2", "source": "made up"]])
            // One with enough, one that is used up from the start, and one whose price goes away.
            try await owner.call(.post, "/api/tasks", self.form(provider, ["tokens": 100_000], "First"))
            try await owner.call(.post, "/api/tasks", self.form(provider, ["tokens": 20], "Second"))
            try await owner.call(.post, "/api/tasks", self.form(provider, money, "Third"))
            try await owner.approveTasks()
            try await owner.call(.put, rates, ["model": "small"])
            try await server.runDueTasks(now: self.hour)
            var view = try await owner.object(.get, "/api/tasks")
            let runs = try XCTUnwrap(view["runs"] as? [[String: Any]])
            let chat = try XCTUnwrap(runs.last?["chat"] as? String)
            _ = try await owner.finishedReply(in: chat)
            let requests = await fake.requests
            XCTAssertEqual(requests.count, 2, "the test and the first task")
            XCTAssertTrue(requests[1].contains("First"))
            XCTAssertEqual(runs.compactMap { $0["problem"] as? String }, [HomeError.unknownTaskCost.localizedDescription, HomeError.taskLimit.localizedDescription, ""])
            view = try await owner.object(.get, "/api/tasks")
            let tasks = try XCTUnwrap(view["tasks"] as? [[String: Any]])
            // A new month settles a limit by itself. A price needs a person.
            XCTAssertEqual(tasks.map { $0["state"] as? String }, ["active", "active", "failed"])
            XCTAssertEqual((tasks[0]["used"] as? [String: Any])?["output"] as? Int, 2)
            XCTAssertEqual((tasks[1]["used"] as? [String: Any])?["messages"] as? Int, 0)
            XCTAssertNil(tasks[0]["cost"], "unknown, not zero")
            XCTAssertEqual((tasks[2]["budget"] as? [String: Any])?["money"] as? [String: String], ["currency": "USD", "amount": "1.50"])
        }
    }

    /// The month ends while an earlier task holds up this one. What is sent in the new month counts there.
    func testADelayedRunIsChargedToTheMonthItIsSentIn() async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let month = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: HomeStore.month(of: Date().addingTimeInterval(7_200))))
            let due = month.addingTimeInterval(-1_800), late = month.addingTimeInterval(60), clock = Calendar.current.dateComponents([.hour, .minute], from: due)
            for prompt in ["First", "Second", "Third"] {
                var form = self.form(provider, ["tokens": 5_000], prompt)
                form["when"] = ["frequency": "daily", "zone": TimeZone.current.identifier, "hour": clock.hour ?? 0, "minute": clock.minute ?? 0]
                try await owner.call(.post, "/api/tasks", form)
            }
            try await owner.approveTasks(days: 90)
            let store = server.store, sam = try XCTUnwrap(try store.account(named: "Sam")?.account.id)
            let tasks = ["First", "Second", "Third"].compactMap { prompt in try? store.tasks(of: sam).first { $0.prompt == prompt } }
            XCTAssertEqual(tasks.count, 3)
            // Earlier days, so that this one is what is due.
            try store.db.locked { try store.db.execute("UPDATE task SET processed = ?", [.int(Int(due.timeIntervalSince1970) - 86_400)]) }
            func use(_ task: PromptTask, _ output: Int, at date: Date) throws {
                let entry = try store.reserve(for: sam, provider: try store.providers()[0], model: "small", bytes: 3, output: output, task: task, now: date).entry
                try store.settle(entry, .served(TokenUsage(input: 1, output: output), bytes: 0, .complete))
            }
            // The old month is used up for the second. The new one already is for the third.
            try use(tasks[1], 4_990, at: due.addingTimeInterval(-60))
            try use(tasks[2], 4_990, at: late.addingTimeInterval(-30))
            let before = await fake.requests.count, other = try HomeStore(folder: self.folder, key: self.key)
            try await server.runDueTasks { (try? other.taskRuns(of: sam).contains { $0.chat != nil }) == true ? late : due }
            let runs = try store.taskRuns(of: sam)
            XCTAssertEqual(runs.map(\.due), [due, due, due])
            XCTAssertEqual(runs.map(\.problem), [HomeError.taskLimit.localizedDescription, "", ""])
            for run in runs { if let chat = run.chat { _ = try await owner.finishedReply(in: chat.uuidString) } }
            let sent = await fake.requests.dropFirst(before)
            XCTAssertEqual(sent.count, 2)
            XCTAssertFalse(sent.contains { $0.contains("Third") })
            let inNew = try store.db.locked { try tasks.map { try store.used(byTask: $0.id, of: sam, now: late).messages } }
            XCTAssertEqual(inNew, [0, 1, 1], "the first was sent before, the second after, the third not at all")
        }
    }

    func testTwoRunsAtOnceShareThePersonsLimit() async throws {
        try await withHome(tasks: true) { owner, server, fake, provider in
            try await owner.call(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account.id)
            for _ in 0..<2 { try await owner.call(.post, "/api/tasks", self.form(provider, ["tokens": 100_000], "please wait")) }
            try await owner.approveTasks()
            try await owner.call(.put, "/api/admin/people/\(sam)/limit", ["tokens": 1_000])
            try await server.runDueTasks(now: self.hour)
            let runs = try server.store.taskRuns(of: sam)
            XCTAssertEqual(runs.map(\.problem), [HomeError.monthlyLimit.localizedDescription, ""])
            // In the month of the runs, which is the next one late on a month's last day.
            XCTAssertLessThanOrEqual(try server.store.usage(of: sam, now: self.hour).used.total, 1_000)
            for _ in 0..<100 where await fake.requests.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
            // Stopping the first one doesn't free what the provider may still charge for.
            await server.replies.stopAll(of: sam)
            try await owner.call(.post, "/api/tasks", self.form(provider, ["tokens": 100_000]))
            try await owner.approveTasks()
            try await server.runDueTasks(now: self.hour.addingTimeInterval(60))
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 2)
            await fake.release()
        }
    }
}
