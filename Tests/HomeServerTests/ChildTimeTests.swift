import Foundation
import XCTest
@testable import HomeServer

final class ChildTimeTests: ChildCase {
    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    private func hours(_ from: Int, _ to: Int, _ zone: String = "America/New_York") -> ChildHours {
        ChildHours(days: Array(repeating: .init(from: from, to: to), count: 7), zone: zone)
    }

    // MARK: Hours

    func testHoursBeginOnTheirMinuteAndEndBeforeIt() throws {
        let day = hours(7 * 60, 20 * 60)
        for (time, open) in [("06:59:59", false), ("07:00:00", true), ("19:59:59", true), ("20:00:00", false)] {
            XCTAssertEqual(day.isOpen(at: try date("2026-06-10T\(time)-04:00")), open, time)
        }
        let all = hours(0, 1440)
        XCTAssertTrue(all.isOpen(at: try date("2026-06-10T00:00:00-04:00")))
        XCTAssertTrue(all.isOpen(at: try date("2026-06-10T23:59:59-04:00")))
        // The same moment is another time elsewhere.
        XCTAssertFalse(hours(7 * 60, 20 * 60, "Asia/Tokyo").isOpen(at: try date("2026-06-10T12:00:00-04:00")))
        XCTAssertEqual(day.opens(after: try date("2026-06-10T21:00:00-04:00")), try date("2026-06-11T07:00:00-04:00"))
        XCTAssertEqual(day.opens(after: try date("2026-06-10T05:00:00-04:00")), try date("2026-06-10T07:00:00-04:00"))
    }

    func testEachWeekdayHasItsOwnHours() throws {
        // 7 June 2026 is a Sunday.
        var days = [ChildHours.Window?](repeating: nil, count: 7)
        days[0] = .init(from: 600, to: 660)
        let sundays = ChildHours(days: days, zone: "UTC")
        XCTAssertTrue(sundays.isOpen(at: try date("2026-06-07T10:30:00Z")))
        XCTAssertFalse(sundays.isOpen(at: try date("2026-06-08T10:30:00Z")))
        XCTAssertEqual(sundays.opens(after: try date("2026-06-07T10:30:00Z")), try date("2026-06-14T10:00:00Z"))
        XCTAssertNil(ChildHours(days: Array(repeating: nil, count: 7), zone: "UTC").opens(after: Date()))
    }

    func testHoursKeepToTheWallClockWhenClocksChange() throws {
        // New York goes ahead on 8 March 2026 at 2:00 and back on 1 November 2026 at 2:00.
        let day = hours(7 * 60, 20 * 60)
        for (time, open) in [("2026-03-08T06:59:59-04:00", false), ("2026-03-08T07:00:00-04:00", true), ("2026-03-08T20:00:00-04:00", false),
                             ("2026-11-01T06:59:59-05:00", false), ("2026-11-01T07:00:00-05:00", true), ("2026-11-01T19:59:59-05:00", true)] {
            XCTAssertEqual(day.isOpen(at: try date(time)), open, time)
        }
        // A start that is skipped becomes the next time there is, and a window that is skipped as a whole doesn't open.
        XCTAssertFalse(hours(150, 240).isOpen(at: try date("2026-03-08T01:59:59-05:00")))
        XCTAssertTrue(hours(150, 240).isOpen(at: try date("2026-03-08T03:00:00-04:00")))
        XCTAssertFalse(hours(120, 180).isOpen(at: try date("2026-03-08T03:00:00-04:00")))
        // Hours that ended don't open again when their time comes back.
        XCTAssertTrue(hours(0, 90).isOpen(at: try date("2026-11-01T01:29:00-04:00")))
        XCTAssertFalse(hours(0, 90).isOpen(at: try date("2026-11-01T01:30:00-04:00")))
        XCTAssertFalse(hours(0, 90).isOpen(at: try date("2026-11-01T01:15:00-05:00")))
    }

    // MARK: The limits for a day

    func testMinutesCountOncePerFiveMinutes() throws {
        let start = try date("2026-06-10T10:00:00Z")
        func minutes(_ sent: [Double], now: Double) -> Int { ChildUse(times: sent.map { start.addingTimeInterval($0 * 60) }, now: start.addingTimeInterval(now * 60)).minutes }
        XCTAssertEqual(minutes([], now: 60), 0)
        XCTAssertEqual(minutes([0], now: 2), 2)
        XCTAssertEqual(minutes([0], now: 60), 5)
        XCTAssertEqual(minutes([0, 3], now: 60), 8)
        XCTAssertEqual(minutes([0, 0, 1], now: 60), 6)
        XCTAssertEqual(minutes([0, 30], now: 60), 10)
    }

    /// Asks the ledger as a question would, at a made-up time.
    private func book(_ home: Family, _ time: String) throws -> HomeError? {
        let provider = try XCTUnwrap(try home.server.store.providers().first), now = try date(time)
        do {
            _ = try home.server.store.reserve(for: home.child, provider: provider, model: "small", bytes: 30, output: 10, now: now)
            return nil
        } catch let error as HomeError { return error }
    }

    func testTheDaysLimitsStartAgainAtMidnightThere() async throws {
        try await withChild { home in
            try await home.rules(["daily": ["messages": 2], "hours": ["days": Family.always, "zone": "America/New_York"]])
            XCTAssertNil(try self.book(home, "2026-06-10T22:00:00-04:00"))
            XCTAssertNil(try self.book(home, "2026-06-10T22:01:00-04:00"))
            XCTAssertEqual(try self.book(home, "2026-06-10T23:59:59-04:00"), .childDay)
            XCTAssertNil(try self.book(home, "2026-06-11T00:00:00-04:00"))

            try await home.rules(["daily": ["minutes": 10]])
            XCTAssertNil(try self.book(home, "2026-06-12T10:00:00-04:00"))
            XCTAssertNil(try self.book(home, "2026-06-12T11:00:00-04:00"))
            XCTAssertNil(try self.book(home, "2026-06-12T11:04:00-04:00"), "nine minutes so far")
            XCTAssertEqual(try self.book(home, "2026-06-12T11:05:30-04:00"), .childDay)
            // Changes count at once, both ways.
            try await home.rules(["daily": ["minutes": 30]])
            XCTAssertNil(try self.book(home, "2026-06-12T11:06:00-04:00"))
            try await home.rules(["daily": ["minutes": 0]])
            XCTAssertEqual(try self.book(home, "2026-06-13T11:06:00-04:00"), .childDay)
        }
    }

    func testHoursAreCheckedWhereAQuestionIsBooked() async throws {
        try await withChild { home in
            try await home.rules(["hours": ["days": Array(repeating: ["from": 420, "to": 1200], count: 7), "zone": "America/New_York"]])
            XCTAssertEqual(try self.book(home, "2026-06-10T06:59:00-04:00"), .childHours)
            XCTAssertNil(try self.book(home, "2026-06-10T07:00:00-04:00"))
            XCTAssertEqual(try self.book(home, "2026-06-10T20:00:00-04:00"), .childHours)
        }
    }

    func testQuestionsAtTheSameMomentShareTheLimit() async throws {
        try await withChild { home in
            try await home.rules(["daily": ["messages": 2]])
            let session = home.robin.session ?? "", provider = home.provider, client = home.robin.client
            let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
                for number in 0..<12 {
                    group.addTask {
                        try await client.execute(uri: "/api/messages", method: .post, headers: [.authorization: "Bearer " + session, .origin: "http://localhost", .contentType: "application/json"],
                                                 body: .init(string: #"{"provider":"\#(provider)","model":"small","text":"Number \#(number)"}"#)) { Int($0.status.code) }
                    }
                }
                return try await group.reduce(into: [Int]()) { $0.append($1) }
            }
            // The third reply at once is refused for being too many, or for the limit.
            XCTAssertEqual(statuses.filter { $0 == 200 }.count, 2, "\(statuses)")
            try await Task.sleep(for: .milliseconds(200))
            let sent = await home.sent()
            XCTAssertEqual(sent, 2)
            let own = try await home.robin.object(.get, "/api/rules")
            let time = try XCTUnwrap(own["time"] as? [String: Any])
            XCTAssertEqual(time["state"] as? String, "used")
            XCTAssertEqual(time["messagesLeft"] as? Int, 0)
            try await home.ask("One more", expect: 403)
        }
    }

    func testAQuestionThatTheProviderRefusedDoesNotCount() async throws {
        try await withChild { home in
            try await home.rules(["daily": ["messages": 1]])
            let failed = try await home.ask("please fail")
            _ = try await home.robin.finishedReply(in: try XCTUnwrap(failed["id"] as? String))
            // The last one of the day isn't refused for being counted already.
            let chat = try await home.ask("Hi")
            let reply = try await home.robin.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            XCTAssertEqual(reply["state"] as? String, "done")
            try await home.ask("Hi", expect: 403)
        }
    }

    // MARK: Pause and more time

    func testAPauseStopsRepliesAndHoldsEverythingUntilItIsTakenBack() async throws {
        try await withChild { home in
            let chat = try await home.ask("please wait"), id = try XCTUnwrap(chat["id"] as? String)
            // A pause before it is sent refuses it instead.
            for _ in 0..<250 where await home.sent() < 1 { try await Task.sleep(for: .milliseconds(20)) }
            try await home.rules(["paused": true])
            let reply = try await home.robin.finishedReply(in: id)
            XCTAssertEqual(reply["state"] as? String, "stopped")
            try await home.owner.call(.put, "/api/admin/people/\(home.child)/more-time", ["minutes": 30])
            try await home.ask("Hi", expect: 403)
            let own = try await home.robin.object(.get, "/api/rules")
            XCTAssertEqual((own["time"] as? [String: Any])?["state"] as? String, "paused")
            try await home.robin.call(.get, "/api/chats/\(id)")
            await home.fake.release()
            try await home.rules(["paused": false])
            try await home.ask("Hi")
        }
    }

    func testAChildAsksForMoreTimeAndAParentAnswers() async throws {
        try await withChild { home in
            let path = "/api/admin/people/\(home.child)/more-time"
            func waiting() async throws -> Bool {
                let list = try await home.owner.call(.get, "/api/admin/children") as? [[String: Any]]
                XCTAssertEqual(list?.compactMap { $0["name"] as? String }, ["Robin"])
                return (list?.first?["time"] as? [String: Any])?["asked"] != nil
            }
            try await home.rules(["daily": ["messages": 0]])
            try await home.ask("Hi", expect: 403)
            var asked = try await waiting()
            XCTAssertFalse(asked)
            try await home.robin.call(.post, "/api/rules/more-time", [:])
            try await home.robin.call(.post, "/api/rules/more-time", [:])
            asked = try await waiting()
            XCTAssertTrue(asked)
            try await home.ask("Hi", expect: 403)

            for wrong in [0, 4, 241] { try await home.owner.call(.put, path, ["minutes": wrong], expect: 400) }
            try await home.owner.call(.put, path, ["minutes": 30])
            asked = try await waiting()
            XCTAssertFalse(asked)
            try await home.ask("Hi")
            // A no ends what was given, and the next wish has to wait a little.
            try await home.robin.call(.post, "/api/rules/more-time", [:])
            try await home.owner.call(.put, path, [:])
            try await home.ask("Hi", expect: 403)
            try await home.robin.call(.post, "/api/rules/more-time", [:], expect: 429)
            XCTAssertNoThrow(try home.server.store.askForMore(home.child, now: Date().addingTimeInterval(MoreTime.rest + 5)))

            // Nobody gives time to themselves, and adults have no such rules.
            try await home.robin.call(.put, path, ["minutes": 30], expect: 403)
            try await home.owner.call(.post, "/api/rules/more-time", [:], expect: 400)
        }
    }

    func testMoreTimeEndsAndOnlyLiftsTheTime() async throws {
        try await withChild { home in
            let store = home.server.store, sam = try XCTUnwrap(try store.account(named: "Sam")).account.id
            try await home.rules(["hours": ["days": Array(repeating: ["from": 420, "to": 1200], count: 7), "zone": "UTC"], "daily": ["messages": 1]])
            XCTAssertEqual(try self.book(home, "2026-06-10T21:00:00Z"), .childHours)
            try store.giveMore(20, to: home.child, by: sam, now: try self.date("2026-06-10T21:00:00Z"))
            XCTAssertNil(try self.book(home, "2026-06-10T21:00:00Z"))
            XCTAssertNil(try self.book(home, "2026-06-10T21:19:59Z"))
            XCTAssertEqual(try self.book(home, "2026-06-10T21:20:00Z"), .childHours)
            // The month's tokens and the choice of model still hold.
            try store.giveMore(20, to: home.child, by: sam, now: try self.date("2026-06-10T22:00:00Z"))
            try store.setLimit(0, of: home.child, by: sam)
            XCTAssertEqual(try self.book(home, "2026-06-10T22:01:00Z"), .monthlyLimit)
            try await home.rules(["models": [Any]()])
            XCTAssertEqual(try self.book(home, "2026-06-10T22:01:00Z"), .childModel)
        }
    }

    func testWrongHoursAndLimitsAreRefused() async throws {
        try await withChild(ready: false) { home in
            let before = try home.server.store.db.locked { try home.server.store.savedRules(of: home.child) }
            let day: [String: Int] = ["from": 0, "to": 1440]
            for days in [Array(repeating: day, count: 6), Array(repeating: ["from": 600, "to": 600], count: 7), Array(repeating: ["from": -1, "to": 600], count: 7),
                         Array(repeating: ["from": 0, "to": 1441], count: 7)] {
                try await home.rules(["hours": ["days": days]], expect: 400)
            }
            try await home.rules(["hours": ["days": Family.always, "zone": "Nowhere/Land"]], expect: 400)
            for daily in [["messages": -1], ["minutes": 1441]] { try await home.rules(["daily": daily], expect: 400) }
            XCTAssertEqual(try home.server.store.db.locked { try home.server.store.savedRules(of: home.child) }, before)
        }
    }

    func testANewChildStartsWithTheDefaults() {
        let rules = ChildRules()
        XCTAssertEqual(rules.hours.days, Array(repeating: .init(from: 420, to: 1200), count: 7))
        XCTAssertEqual(rules.daily, ChildDaily(messages: 30, minutes: 60))
        XCTAssertFalse(rules.paused)
        XCTAssertEqual(rules.models, [])
        XCTAssertFalse(rules.internet)
    }
}
