import Foundation
import XCTest
@testable import HomeServer

/// Made-up children's accounts.
final class ChildTests: HomeTestCase {
    private func id(_ name: String, _ owner: Browser) async throws -> String {
        let people = try await owner.people()
        return try XCTUnwrap(people[name]?["id"] as? String)
    }

    private func rules(_ view: [String: Any], _ key: String = "rules") throws -> [String: Any] {
        try XCTUnwrap(view[key] as? [String: Any])
    }

    /// The addresses a child may use before a parent has set anything. Everything else has to refuse.
    private let open: Set<String> = [
        "POST /api/password", "DELETE /api/sessions/others", "GET /api/usage", "GET /api/rules", "POST /api/rules/more-time", "GET /api/models",
        "GET /api/chats", "GET /api/chats/:id", "PATCH /api/chats/:id", "DELETE /api/chats/:id", "POST /api/chats/search",
        "POST /api/chats/:id/stop", "GET /api/chats/:id/reply", "PUT /api/folders",
        // Only fills the message box. What is sent goes through the rules.
        "GET /api/voice", "POST /api/voice/text",
        // Always empty for a child, who has no digests or scheduled questions.
        "GET /api/notices", "POST /api/notices/opened"
    ]

    /// A new address refuses children until someone lists it above.
    func testAnUnconfiguredChildReachesNoModelToolOrSharedThing() async throws {
        try await withHome(children: true) { owner, _, fake, provider in
            try await owner.call(.post, "/api/facts", ["title": "wombat fact", "text": "Bo is a wombat.", "shared": true])
            let files = try await owner.files()
            let shared = try XCTUnwrap(files["wombat fact"])
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            for route in AccessTests.routes where route.level != .anyone && !self.open.contains(route.name) {
                var form = route.form
                if form["provider"] != nil { form["provider"] = provider }
                try await robin.call(route.method, route.path(shared), route.method == .get || route.method == .delete ? nil : form, expect: 403)
            }
            let models = try await robin.call(.get, "/api/models") as? [Any]
            XCTAssertEqual(models?.count, 0)
            let news = try await robin.call(.get, "/api/notices") as? [Any]
            XCTAssertEqual(news?.count, 0)
            try await robin.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi", "files": [shared]], expect: 403)
            XCTAssertFalse(robin.received.contains("wombat"))
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
        }
    }

    func testChildAccountsAreOffUntilAnAdminTurnsThemOn() async throws {
        try await withHome { owner, server, _, _ in
            let view = try await owner.object(.get, "/api/admin/people")
            XCTAssertEqual(view["canInviteChildren"] as? Bool, false)
            try await owner.call(.post, "/api/admin/people", ["name": "Robin", "role": "child"], expect: 403)
            XCTAssertEqual(try server.store.people().map(\.name), ["Sam"])
        }
    }

    func testParentsManageAChildAndOthersDoNot() async throws {
        try await withHome(children: true) { owner, _, _, _ in
            let alex = Browser(owner.client), kim = Browser(owner.client), robin = Browser(owner.client), jo = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await kim.join(try await owner.invite("Kim"))
            // An admin is a parent as much as the owner is.
            try await robin.join(try await alex.invite("Robin", role: "child"))
            try await jo.join(try await owner.invite("Jo", role: "child"))
            let child = try await self.id("Robin", owner), path = "/api/admin/people/\(child)/rules"

            let standard = try await alex.object(.get, path)
            XCTAssertEqual(standard["name"] as? String, "Robin")
            XCTAssertEqual(try self.rules(standard)["deletesChats"] as? Bool, false)
            for parent in [alex, owner] {
                let on = parent === alex
                let changed = try await parent.object(.patch, path, ["deletesChats": on])
                XCTAssertEqual(try self.rules(changed)["deletesChats"] as? Bool, on)
                XCTAssertEqual(try self.rules(changed, "defaults")["deletesChats"] as? Bool, false)
                let own = try await robin.object(.get, "/api/rules")
                XCTAssertEqual(try self.rules(own)["deletesChats"] as? Bool, on, "the child sees the same rules at once")
            }
            // A setting that isn't named stays.
            try await owner.call(.patch, path, ["deletesChats": true])
            let kept = try await owner.object(.patch, path, [:])
            XCTAssertEqual(try self.rules(kept)["deletesChats"] as? Bool, true)

            for other in [kim, robin, jo] {
                try await other.call(.get, path, expect: 403)
                try await other.call(.patch, path, ["deletesChats": false], expect: 403)
            }
            let other = try await jo.object(.get, "/api/rules")
            XCTAssertEqual(try self.rules(other)["deletesChats"] as? Bool, false, "each child has rules of their own")
            let adult = try await kim.object(.get, "/api/rules")
            XCTAssertNil(adult["rules"])
            for name in ["Kim", "Alex"] {
                let id = try await self.id(name, owner)
                try await owner.call(.get, "/api/admin/people/\(id)/rules", expect: 400)
                try await owner.call(.patch, "/api/admin/people/\(id)/rules", ["deletesChats": true], expect: 400)
            }
            try await owner.call(.get, "/api/admin/people/\(UUID())/rules", expect: 404)
            let events = try await owner.call(.get, "/api/admin/activity") as? [[String: Any]] ?? []
            XCTAssertEqual(events.filter { $0["kind"] as? String == "childRulesChanged" }.compactMap { $0["subject"] as? String }, ["Robin", "Robin", "Robin"])
        }
    }

    func testAChildDeletesAChatOnlyIfAParentAllowsIt() async throws {
        try await withHome(children: true) { owner, server, _, _ in
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            let child = try await self.id("Robin", owner), account = try XCTUnwrap(try server.store.account(named: "Robin")).account
            let chat = try server.store.chats(of: account).create(provider: UUID(), named: "Fake", model: "small", prompt: "Why is the sky blue?")
            try await robin.call(.delete, "/api/chats/\(chat.id)", expect: 403)
            XCTAssertEqual(try server.store.chats(of: account).chats().count, 1)
            try await owner.call(.patch, "/api/admin/people/\(child)/rules", ["deletesChats": true])
            try await robin.call(.delete, "/api/chats/\(chat.id)", expect: 204)
            XCTAssertEqual(try server.store.chats(of: account).chats().count, 0)
        }
    }

    /// Someone who becomes a child account loses what an adult has, also a reply that is still arriving.
    func testAMemberWhoBecomesAChildKeepsNothingOfAnAdult() async throws {
        try await withHome(children: true) { owner, _, fake, provider in
            let alex = Browser(owner.client), kim = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await kim.join(try await owner.invite("Kim"))
            let id = try await self.id("Kim", owner)
            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            // A change before it is sent refuses it instead.
            for _ in 0..<250 where await fake.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try await alex.call(.patch, "/api/admin/people/\(id)", ["role": "child"], expect: 403)
            try await owner.call(.patch, "/api/admin/people/\(id)", ["role": "child"])
            let reply = try await kim.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            XCTAssertEqual(reply["state"] as? String, "stopped")
            await fake.release()
            for path in ["files", "projects", "tasks", "digests", "memory", "demo"] { try await kim.call(.get, "/api/" + path, expect: 403) }
            try await owner.call(.patch, "/api/admin/people/\(id)", ["role": "member"])
            try await kim.call(.get, "/api/files")
        }
    }

    func testRulesFromAnEarlierBuildGetTheDefaultOfANewSetting() throws {
        XCTAssertEqual(try JSONDecoder().decode(ChildRules.self, from: Data("{}".utf8)), ChildRules())
        XCTAssertEqual(try JSONDecoder().decode(ChildRules.self, from: Data(#"{"deletesChats":true,"later":1}"#.utf8)).deletesChats, true)
    }

    func testABirthdayMayBeOnlyAYearAndCountsAsTheYoungestAge() {
        func day(_ year: Int, _ month: Int, _ day: Int) -> Date { Calendar.gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12))! }
        let full = Birthday(year: 2016, month: 2, day: 29)
        XCTAssertEqual(full.age(on: day(2025, 2, 28)), 8)
        XCTAssertEqual(full.age(on: day(2025, 3, 1)), 9)
        XCTAssertEqual(full.age(on: day(2024, 2, 29)), 8)
        let month = Birthday(year: 2016, month: 4)
        XCTAssertEqual(month.age(on: day(2026, 4, 29)), 9)
        XCTAssertEqual(month.age(on: day(2026, 4, 30)), 10)
        let year = Birthday(year: 2016)
        XCTAssertEqual(year.age(on: day(2026, 12, 30)), 9)
        XCTAssertEqual(year.age(on: day(2026, 12, 31)), 10)
        XCTAssertEqual(year.age(on: day(2016, 1, 1)), 0)

        let today = day(2026, 6, 15)
        for possible in [full, month, year, Birthday(year: 2026), Birthday(year: 2026, month: 6, day: 15), Birthday(year: 2006)] {
            XCTAssertTrue(possible.isPossible(on: today), "\(possible)")
        }
        for wrong in [Birthday(year: 2027), Birthday(year: 2026, month: 7), Birthday(year: 2017, month: 2, day: 29), Birthday(year: 2016, day: 3),
                      Birthday(year: 2016, month: 13), Birthday(year: 2016, month: 4, day: 31), Birthday(year: 2005), Birthday(year: 16)] {
            XCTAssertFalse(wrong.isPossible(on: today), "\(wrong)")
        }
    }

    func testOnlyParentsSeeTheBirthday() async throws {
        try await withHome(children: true) { owner, _, _, _ in
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            let child = try await self.id("Robin", owner), path = "/api/admin/people/\(child)/rules"
            let year = Calendar.gregorian.component(.year, from: Date()) - 9
            let set = try await owner.object(.patch, path, ["born": ["year": year]])
            XCTAssertEqual(try self.rules(set)["born"] as? [String: Int], ["year": year])
            XCTAssertTrue([8, 9].contains(set["age"] as? Int))
            for wrong in [["year": year, "day": 3], ["year": 1850], ["year": year + 30]] { try await owner.call(.patch, path, ["born": wrong], expect: 400) }
            let other = try await owner.object(.patch, path, ["deletesChats": true])
            XCTAssertEqual(try self.rules(other)["born"] as? [String: Int], ["year": year], "it stays when something else changes")

            for own in ["rules", "state", "usage", "chats"] { try await robin.call(.get, "/api/" + own) }
            XCTAssertFalse(robin.received.contains(String(year)))
            XCTAssertFalse(robin.received.contains("born"))
            owner.received = ""
            try await owner.call(.get, "/api/admin/activity")
            XCTAssertFalse(owner.received.contains("born"), "the activity says that rules changed, not what they are")

            let gone = try await owner.object(.patch, path, ["born": [String: Int]()])
            XCTAssertNil(try self.rules(gone)["born"])
            XCTAssertNil(gone["age"])
        }
    }
}
