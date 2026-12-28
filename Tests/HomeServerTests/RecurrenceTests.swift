import Foundation
import XCTest
@testable import HomeServer

/// When tasks run, on made-up clocks. Nothing here sends anything.
final class RecurrenceTests: HomeTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ zone: String = "UTC") -> Date {
        calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func text(_ dates: [Date], _ zone: String = "UTC") -> [String] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: zone)
        format.dateFormat = "EEE MM-dd HH:mm"
        return dates.map(format.string)
    }

    private func made(_ form: [String: Any], now: Date) throws -> Recurrence {
        try JSONDecoder().decode(RecurrenceForm.self, from: JSONSerialization.data(withJSONObject: form)).timing(now: now)
    }

    /// A store with one task. The model doesn't matter, because nothing is sent.
    private func start(_ timing: Recurrence, now: Date) throws -> (store: HomeStore, person: UUID) {
        let store = try HomeStore(folder: folder, key: key)
        let person = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery")).id
        let provider = Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "https://example.com/v1")!, key: secret)
        try store.addTask("Morning", prompt: "What is on today?", provider: provider, model: "small", files: [], timing: timing, budget: TaskBudget(tokens: 100_000, money: nil), for: person, now: now)
        return (store, person)
    }

    /// One look by the scheduler. Returns the slots it would send.
    @discardableResult
    private func look(_ store: HomeStore, _ now: Date) throws -> [Date] {
        try store.dueTasks(now: now).compactMap { task, person, due in try store.claim(task, for: person, due: due, now: now).map { _ in due } }
    }

    func testCustomRules() throws {
        let now = date(2026, 1, 1, 12) // A Thursday.
        XCTAssertEqual(text(try made(["frequency": "weekly", "weekdays": [2, 4, 6], "hour": 8, "minute": 15, "zone": "UTC"], now: now).preview(after: now)),
                       ["Fri 01-02 08:15", "Mon 01-05 08:15", "Wed 01-07 08:15", "Fri 01-09 08:15", "Mon 01-12 08:15"])
        // Every second week starts with the next run there is, also when that is next week. Weeks begin on Monday.
        XCTAssertEqual(text(try made(["frequency": "weekly", "weekdays": [1, 6], "weeks": 2, "hour": 8, "minute": 0, "zone": "UTC"], now: now).preview(after: now)),
                       ["Fri 01-02 08:00", "Sun 01-04 08:00", "Fri 01-16 08:00", "Sun 01-18 08:00", "Fri 01-30 08:00"])
        XCTAssertEqual(text(try made(["frequency": "weekly", "weekdays": [3], "weeks": 8, "hour": 8, "minute": 0, "zone": "UTC"], now: now).preview(after: now, count: 3)),
                       ["Tue 01-06 08:00", "Tue 03-03 08:00", "Tue 04-28 08:00"])
        XCTAssertEqual(text(try made(["frequency": "monthly", "day": 31, "hour": 9, "minute": 0, "zone": "UTC"], now: now).preview(after: now)),
                       ["Sat 01-31 09:00", "Sat 02-28 09:00", "Tue 03-31 09:00", "Thu 04-30 09:00", "Sun 05-31 09:00"])
        // The count of weeks goes on over a new year.
        let december = date(2026, 12, 20)
        XCTAssertEqual(text(try made(["frequency": "weekly", "weekdays": [2], "weeks": 2, "hour": 8, "minute": 0, "zone": "UTC"], now: december).preview(after: december, count: 3)),
                       ["Mon 12-21 08:00", "Mon 01-04 08:00", "Mon 01-18 08:00"])
        for wrong in [["weekdays": []], ["weekdays": [8]], ["weekdays": [1], "weeks": 9], ["weekdays": [1], "weeks": 0], ["weekdays": [1], "hour": 24], ["weekdays": [1], "zone": "Nowhere"]] as [[String: Any]] {
            let form = ["frequency": "weekly", "hour": 8, "minute": 0, "zone": "UTC"].merging(wrong) { $1 }
            XCTAssertThrowsError(try made(form, now: now), "\(wrong)")
        }
        for wrong in [["frequency": "monthly", "day": 32, "hour": 8, "minute": 0, "zone": "UTC"], ["frequency": "once", "at": 1000, "zone": "UTC"], ["frequency": "daily", "zone": "UTC"]] as [[String: Any]] {
            XCTAssertThrowsError(try made(wrong, now: now), "\(wrong)")
        }
    }

    func testClockChangesGiveOneRunADayAndMatchThePreview() throws {
        let zone = "America/New_York"
        // 02:30 was skipped on 8 March 2026, and 01:30 came twice on 1 November.
        for (month, day, hour, expected) in [(3, 7, 2, ["Sat 03-07 02:30", "Sun 03-08 03:00", "Mon 03-09 02:30"]),
                                             (10, 31, 1, ["Sat 10-31 01:30", "Sun 11-01 01:30", "Mon 11-02 01:30"])] {
            let begin = date(2026, month, day, 0, 0, zone)
            let timing = try made(["frequency": "daily", "hour": hour, "minute": 30, "zone": zone, "missed": "latest"], now: begin)
            let preview = timing.preview(after: begin, count: 3)
            XCTAssertEqual(text(preview, zone), expected)
            let (store, person) = try start(timing, now: begin)
            var sent: [Date] = []
            for step in 0..<(3 * 24 * 12) { sent += try look(store, begin.addingTimeInterval(Double(step) * 300)) }
            XCTAssertEqual(sent, preview)
            XCTAssertEqual(try store.taskRuns(of: person).map(\.due), preview.reversed())
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testTheMacsOwnTimeZoneDoesNotMatter() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let now = date(2026, 1, 1)
        let timing = try made(["frequency": "weekly", "weekdays": [2], "weeks": 2, "hour": 8, "minute": 0, "zone": "Asia/Tokyo"], now: now)
        let (store, person) = try start(timing, now: now)
        var sent: [Date] = []
        for (day, zone) in ["America/Los_Angeles", "Pacific/Kiritimati", "UTC"].cycled(20).enumerated() {
            NSTimeZone.default = TimeZone(identifier: zone)!
            for hour in 0..<24 { sent += try look(store, date(2026, 1, 1 + day, hour)) }
        }
        XCTAssertEqual(text(sent, "Asia/Tokyo"), ["Mon 01-05 08:00", "Mon 01-19 08:00"])
        XCTAssertEqual(try store.taskRuns(of: person).filter { !$0.problem.isEmpty }, [])
    }

    func testWhatHappensAfterSleep() throws {
        // Daily at 13:00. The Mac slept from noon on the 1st until the given hour on the 4th.
        let noon = date(2026, 1, 1, 12), last = date(2026, 1, 4, 13)
        for (missed, late, runs) in [("skip", 1.0, true), ("skip", 3, false), ("withinHour", 59, true), ("withinHour", 61, false), ("latest", 600, true)] {
            let (store, person) = try start(try made(["frequency": "daily", "hour": 13, "minute": 0, "zone": "UTC", "missed": missed], now: noon), now: noon)
            let woke = last.addingTimeInterval(late * 60)
            var sent = try look(store, woke)
            // Another start of Home, and more looks at the same moment.
            let again = try HomeStore(folder: folder, key: key)
            for _ in 0..<3 { sent += try look(again, woke) + look(store, woke) }
            XCTAssertEqual(sent, runs ? [last] : [], "\(missed) after \(late) minutes")
            let entries = try again.taskRuns(of: person)
            XCTAssertEqual(entries.map(\.due), [last], "one entry, run or missed")
            XCTAssertEqual(entries[0].problem.hasPrefix("4 runs up to this one were missed."), !runs, entries[0].problem)
            XCTAssertEqual(try again.tasks(of: person)[0].next(now: woke), last.addingTimeInterval(86_400))
            XCTAssertEqual(try look(again, last.addingTimeInterval(86_400)), [last.addingTimeInterval(86_400)])
            // A clock that goes back brings nothing back.
            XCTAssertEqual(try look(again, last.addingTimeInterval(60)), [])
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testASingleRunThatWasMissed() throws {
        let noon = date(2026, 1, 1, 12), at = noon.addingTimeInterval(3600)
        for (missed, runs) in [("skip", false), ("latest", true)] {
            let (store, person) = try start(try made(["frequency": "once", "at": at.timeIntervalSince1970, "zone": "UTC", "missed": missed], now: noon), now: noon)
            for hours in [30.0, 31] { try look(store, noon.addingTimeInterval(hours * 3600)) }
            XCTAssertEqual(try store.tasks(of: person)[0].state, runs ? .done : .missed)
            XCTAssertEqual(try store.taskRuns(of: person).map { $0.problem.isEmpty }, [runs])
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testAPageCanPreviewWithoutSaving() async throws {
        try await withHome { owner, server, fake, _ in
            XCTAssertFalse(server.runsPromptTasks)
            let view = try await owner.object(.post, "/api/tasks/preview", ["frequency": "monthly", "day": 31, "hour": 9, "minute": 0, "zone": "Europe/Berlin"])
            XCTAssertEqual((view["dates"] as? [String])?.count, 5)
            try await owner.call(.post, "/api/tasks/preview", ["frequency": "monthly", "hour": 9, "minute": 0, "zone": "UTC"], expect: 400)
            let tasks = try await owner.object(.get, "/api/tasks")
            XCTAssertEqual((tasks["tasks"] as? [Any])?.count, 0)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
            owner.session = nil
            try await owner.call(.post, "/api/tasks/preview", ["frequency": "daily", "hour": 9, "minute": 0, "zone": "UTC"], expect: 401)
        }
    }
}

private extension Array {
    func cycled(_ count: Int) -> [Element] { (0..<count).map { self[$0 % self.count] } }
}
