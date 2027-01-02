import Foundation
import XCTest
@testable import HomeServer

/// Sharing part of a request and handing it over (#176), from the shared examples in Tests/Browser/requests.json.
final class RequestShareTests: HomeTestCase {
    private func examples() throws -> [String: Any] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Browser/requests.json").standardizedFileURL
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
    }

    private func subset(_ answer: Any?, _ expected: [String: Any], _ name: String, line: UInt = #line) throws {
        let answer = try XCTUnwrap(answer as? [String: Any], name, line: line)
        for (key, value) in expected { XCTAssertEqual(answer[key] as? NSObject, value as? NSObject, "\(name).\(key)", line: line) }
    }

    private struct People {
        let owner: Browser, kim: Browser, alex: Browser, robin: Browser
        let ids: [String: String]
    }

    private func people(_ owner: Browser) async throws -> People {
        let kim = Browser(owner.client), alex = Browser(owner.client), robin = Browser(owner.client)
        try await kim.join(try await owner.invite("Kim"))
        try await alex.join(try await owner.invite("Alex"))
        try await robin.join(try await owner.invite("Robin", role: "child"))
        try await owner.call(.put, "/api/admin/features", ["requests": true])
        var ids: [String: String] = [:]
        for (name, person) in try await owner.people() { ids[name] = person["id"] as? String }
        return People(owner: owner, kim: kim, alex: alex, robin: robin, ids: ids)
    }

    func testKimSharesWithSamWhoTakesItOnAndKimWithdrawsIt() async throws {
        let examples = try examples()
        let share = try XCTUnwrap(examples["share"] as? [String: Any]), new = try XCTUnwrap(examples["new"] as? [String: Any])
        try await withHome(children: true) { owner, server, fake, _ in
            let p = try await self.people(owner)
            let made = try await p.kim.object(.post, "/api/requests", new)
            let id = try XCTUnwrap(made["id"] as? String), path = "/api/requests/\(id)"
            let sam = try XCTUnwrap(p.ids["Sam"])
            var choice = try XCTUnwrap(share["choice"] as? [String: Any])
            choice["to"] = sam

            // Kim sees exactly what would go, and to whom. Nothing is saved yet.
            let preview = try await p.kim.object(.post, path + "/share", choice)
            try self.subset(preview, try XCTUnwrap(share["preview"] as? [String: Any]), "preview")
            XCTAssertNotNil(preview["answerBy"] as? String, "three days to answer when no time is given")
            var shared = try await p.owner.call(.get, "/api/shared") as? [Any]
            XCTAssertEqual(shared?.count, 0)

            // A changed request after the preview is refused, and so is a preview for someone else.
            var agreed = choice
            agreed["fingerprint"] = preview["fingerprint"]
            agreed["answerBy"] = preview["answerBy"]
            _ = try await p.kim.call(.patch, path, ["version": 1, "nextStep": "Buy a washer"])
            try await p.kim.call(.post, path + "/shares", agreed, expect: 409)
            var other = agreed
            other["to"] = p.ids["Alex"]
            try await p.kim.call(.post, path + "/shares", other, expect: 409)
            // Nobody can be chosen who isn't an adult here, or Kim herself.
            for to in [p.ids["Robin"], p.ids["Kim"], UUID().uuidString] {
                choice["to"] = to
                try await p.kim.call(.post, path + "/share", choice, expect: 404)
            }
            choice["to"] = sam
            let fresh = try await p.kim.object(.post, path + "/share", choice)
            agreed["fingerprint"] = fresh["fingerprint"]
            agreed["answerBy"] = fresh["answerBy"]
            let after = try await p.kim.call(.post, path + "/shares", agreed)
            try self.subset(after, try XCTUnwrap(share["afterShare"] as? [String: Any]), "afterShare")

            // Sam gets only the lines Kim agreed to, never the note or the history.
            p.owner.received = ""
            shared = try await p.owner.call(.get, "/api/shared") as? [Any]
            let seen = try XCTUnwrap(shared?.first as? [String: Any])
            var expected = try XCTUnwrap(share["ownerSees"] as? [String: Any])
            expected["lines"] = fresh["lines"]
            try self.subset(seen, expected, "ownerSees")
            for hidden in (share["neverShown"] as? [String] ?? []) + [id, "evidence", "proposedFix"] { XCTAssertFalse(p.owner.received.contains(hidden), hidden) }
            let alexSees = try await p.alex.call(.get, "/api/shared") as? [Any]
            XCTAssertEqual(alexSees?.count, 0)
            try await p.robin.call(.get, "/api/shared", expect: 403)
            let shareID = try XCTUnwrap(seen["id"] as? String)
            try await p.alex.call(.post, "/api/shared/\(shareID)/answer", ["accept": true], expect: 404)

            // Sam takes it on, once. The other answer from a second tab is refused.
            let accepted = try await p.owner.object(.post, "/api/shared/\(shareID)/answer", ["accept": true])
            XCTAssertEqual(accepted["answer"] as? String, "accepted")
            try await p.owner.call(.post, "/api/shared/\(shareID)/answer", ["accept": true])
            try await p.owner.call(.post, "/api/shared/\(shareID)/answer", ["accept": false], expect: 409)
            var view = try await p.kim.object(.get, path)
            XCTAssertEqual(view["responsible"] as? String, "Sam")
            // Only one person at a time is asked.
            var ask = choice
            ask["to"] = p.ids["Alex"]
            let second = try await p.kim.object(.post, path + "/share", ask)
            ask["fingerprint"] = second["fingerprint"]
            ask["answerBy"] = second["answerBy"]
            try await p.kim.call(.post, path + "/shares", ask, expect: 409)

            // Sam says it's fixed. It still waits for Kim.
            try await p.owner.call(.post, "/api/shared/\(shareID)/fix", ["text": "Replaced the washer."])
            view = try await p.kim.object(.get, path)
            XCTAssertEqual(view["state"] as? String, "awaitingConfirmation")

            // Kim withdraws it: Sam finds nothing, and a late answer changes nothing. It is Kim's again.
            try await p.kim.call(.delete, path + "/shares/\(shareID)")
            shared = try await p.owner.call(.get, "/api/shared") as? [Any]
            XCTAssertEqual(shared?.count, 0)
            try await p.owner.call(.post, "/api/shared/\(shareID)/answer", ["accept": true], expect: 404)
            try await p.owner.call(.post, "/api/shared/\(shareID)/fix", ["text": "Again"], expect: 404)
            view = try await p.kim.object(.get, path)
            XCTAssertEqual(view["responsible"] as? String, "Kim")
            XCTAssertEqual(view["private"] as? Bool, true)
            XCTAssertEqual((view["shares"] as? [[String: Any]])?.first?["withdrawn"] as? Bool, true, "Kim still sees what went where")

            // Asked now, Alex declines. It stays Kim's.
            let asked = try await p.kim.object(.post, path + "/share", ask)
            ask["fingerprint"] = asked["fingerprint"]
            ask["answerBy"] = asked["answerBy"]
            try await p.kim.call(.post, path + "/shares", ask)
            let alexList = try await p.alex.call(.get, "/api/shared") as? [[String: Any]]
            let alexShare = try XCTUnwrap(alexList?.first?["id"] as? String)
            try await p.alex.call(.post, "/api/shared/\(alexShare)/answer", ["accept": false])
            view = try await p.kim.object(.get, path)
            XCTAssertEqual(view["responsible"] as? String, "Kim")

            // Removing the request takes every share with it.
            try await p.kim.call(.post, path + "/steps", ["version": view["version"] as? Int ?? 0, "step": "cancel"])
            try await p.kim.call(.delete, path)
            let alexAfter = try await p.alex.call(.get, "/api/shared") as? [Any]
            XCTAssertEqual(alexAfter?.count, 0)
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
            _ = server
        }
    }

    func testAHandoverThatNobodyAnswersStaysWithTheSender() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let share = RequestShare(id: UUID(), request: UUID(), sender: UUID(), recipient: UUID(), shown: [], handoff: true,
                                 answerBy: now.addingTimeInterval(60), answer: .waiting, version: 1, created: now)
        XCTAssertFalse(share.ranOut(now: now))
        XCTAssertTrue(share.ranOut(now: now.addingTimeInterval(61)))
        var answered = share
        answered.answer = .declined
        XCTAssertFalse(answered.ranOut(now: now.addingTimeInterval(61)))
    }

    func testTheConsentCoversTheRoleToo() async throws {
        // The people in this home include a child, so child accounts are on.
        try await withHome(children: true) { owner, server, _, _ in
            let p = try await self.people(owner)
            let made = try await p.kim.object(.post, "/api/requests", ["submission": "role-change-0001", "title": "Porch light flickers"])
            let path = "/api/requests/\(made["id"] as? String ?? "")"
            let alex = try XCTUnwrap(p.ids["Alex"])
            var choice: [String: Any] = ["to": alex, "fields": ["title"], "handoff": false]
            let preview = try await p.kim.object(.post, path + "/share", choice)
            // Alex becomes an admin after Kim looked, so what Kim agreed to no longer holds.
            try await owner.call(.patch, "/api/admin/people/\(alex)", ["role": "admin"])
            choice["fingerprint"] = preview["fingerprint"]
            try await p.kim.call(.post, path + "/shares", choice, expect: 409)
            // Fields that may never go are refused, and "what it is" always goes.
            try await p.kim.call(.post, path + "/share", ["to": alex, "fields": ["note"]], expect: 400)
            try await p.kim.call(.post, path + "/share", ["to": alex, "fields": ["nextStep"]], expect: 400)
            _ = server
        }
    }
}
