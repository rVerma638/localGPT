import Foundation
import XCTest
@testable import HomeServer

final class ChildPresetTests: ChildCase {
    private func day(_ year: Int, _ month: Int = 6, _ day: Int = 15) -> Date {
        Calendar.gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testEachAgeHasAPresetAndNoneIsStricterForAnOlderChild() {
        let guide = ChildGuide.standard
        XCTAssertEqual([0, 6, 7, 9, 10, 12, 13, 15, 16, 19].map({ guide.preset(forAge: $0)?.name }), ["little", "little", "young", "young", "older", "older", "teen", "teen", "almostAdult", "almostAdult"])
        let order: [TopicLevel] = [.parent, .careful, .open]
        for (younger, older) in zip(guide.presets, guide.presets.dropFirst()) {
            let a = younger.values, b = older.values
            XCTAssertTrue(a.window.isPossible && b.window.isPossible && a.daily.isPossible && b.daily.isPossible)
            XCTAssertTrue(a.window.from >= b.window.from && a.window.to <= b.window.to, older.name)
            XCTAssertLessThan(a.daily.messages ?? .max, b.daily.messages ?? .max)
            XCTAssertLessThan(a.daily.minutes ?? .max, b.daily.minutes ?? .max)
            for topic in ChildGuide.standard.topics.map(\.id) {
                XCTAssertLessThanOrEqual(order.firstIndex(of: a.topics[topic]!)!, order.firstIndex(of: b.topics[topic]!)!, "\(older.name) \(topic)")
            }
        }
        var rules = ChildRules()
        rules.fill(from: ChildGuide.standard.preset("young")!)
        rules.preset = nil
        XCTAssertEqual(rules, guide.startingRules, "a child of unknown age starts like a young one")
    }

    func testABirthdayPicksTheFirstPresetAndLaterOnesAreOnlySuggested() {
        var rules = ChildGuide.standard.startingRules
        rules.setBorn(Birthday(year: 2017, month: 6, day: 15), now: day(2026), .standard)
        XCTAssertEqual(rules.preset, "young")
        XCTAssertNil(rules.suggestion(now: day(2027, 6, 14), .standard))
        XCTAssertEqual(rules.suggestion(now: day(2027, 6, 15), .standard), "older")
        XCTAssertEqual(rules.daily.messages, 30, "nothing changes by itself")
        // Turned down once, it stays away until the next age.
        rules.keptFrom = "older"
        XCTAssertNil(rules.suggestion(now: day(2029), .standard))
        XCTAssertEqual(rules.suggestion(now: day(2030), .standard), "teen")
        rules.fill(from: ChildGuide.standard.preset("teen")!)
        XCTAssertNil(rules.suggestion(now: day(2030), .standard))
        XCTAssertNil(rules.keptFrom)
    }

    func testAParentsOwnValuesAreNotReplacedByABirthday() {
        var rules = ChildGuide.standard.startingRules
        rules.daily.messages = 5
        rules.setBorn(Birthday(year: 2012), now: day(2026), .standard)
        XCTAssertEqual(rules.daily.messages, 5)
        XCTAssertNil(rules.preset)
        XCTAssertEqual(rules.suggestion(now: day(2026), .standard), "teen")
        // Correcting the birthday doesn't either.
        rules.fill(from: ChildGuide.standard.preset("teen")!)
        rules.setBorn(Birthday(year: 2020), now: day(2026), .standard)
        XCTAssertEqual(rules.preset, "teen")
        XCTAssertEqual(rules.suggestion(now: day(2026), .standard), "little")
        rules.setBorn(nil, now: day(2026), .standard)
        XCTAssertNil(rules.suggestion(now: day(2026), .standard))
    }

    func testAPresetFillsInItsValuesAndLeavesTheRest() async throws {
        try await withChild { home in
            try await home.rules(["hours": ["days": Family.always, "zone": "America/New_York"], "internet": true, "alerts": false, "deletesChats": true])
            // What the same request names wins over the preset.
            let view = try await home.rules(["preset": "older", "daily": ["messages": 7]])
            let rules = try home.server.store.db.locked { try home.server.store.savedRules(of: home.child) }
            XCTAssertEqual(rules.preset, "older")
            XCTAssertEqual(rules.daily, ChildDaily(messages: 7, minutes: nil))
            XCTAssertEqual(rules.voice, .older)
            XCTAssertEqual(rules.level(Self.topic("body")), .careful)
            XCTAssertEqual(rules.hours.days.first, .init(from: 420, to: 1260))
            XCTAssertEqual(rules.hours.zone, "America/New_York")
            XCTAssertTrue(rules.internet && rules.deletesChats && !rules.alerts)
            XCTAssertEqual(rules.models.map(\.model), ["small"])
            XCTAssertEqual((view["presets"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["little", "young", "older", "teen", "almostAdult"])
            try await home.rules(["preset": "grown-up"], expect: 400)

            let year = Calendar.gregorian.component(.year, from: Date()) - 15
            let born = try await home.rules(["born": ["year": year]])
            XCTAssertEqual(born["suggested"] as? String, "teen")
            let kept = try await home.rules(["keptFrom": "teen"])
            XCTAssertNil(kept["suggested"])
            // The child's page gets no preset, which would tell an age.
            home.robin.received = ""
            try await home.robin.call(.get, "/api/rules")
            XCTAssertFalse(home.robin.received.contains("older"))
        }
    }

    func testANewChildWithABirthdayStartsWithTheFittingPreset() async throws {
        try await withHome(children: true) { owner, server, _, _ in
            try await Browser(owner.client).join(try await owner.invite("Jo", role: "child"))
            let child = try XCTUnwrap(try server.store.account(named: "Jo")).account.id
            let year = Calendar.gregorian.component(.year, from: Date()) - 12
            try await owner.call(.patch, "/api/admin/people/\(child)/rules", ["born": ["year": year]])
            XCTAssertEqual(try server.store.db.locked { try server.store.savedRules(of: child) }.preset, "older")
        }
    }
}
