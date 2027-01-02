import Foundation
import XCTest
@testable import HomeServer

/// Household requests (#175), replayed from the shared examples in Tests/Browser/requests.json. All made up.
final class RequestTests: HomeTestCase {
    private var examples: [String: Any] {
        get throws {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Browser/requests.json").standardizedFileURL
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
        }
    }

    private func part(_ name: String) throws -> [String: Any] { try XCTUnwrap(try examples[name] as? [String: Any], name) }

    /// Compares what the example names, with the evidence as its kinds.
    private func check(_ answer: Any?, _ expected: [String: Any], _ name: String, line: UInt = #line) throws {
        let answer = try XCTUnwrap(answer as? [String: Any], name, line: line)
        for (key, value) in expected {
            if key == "evidence" {
                let kinds = (answer["evidence"] as? [[String: Any]])?.map { $0["kind"] as? String ?? "" }
                XCTAssertEqual(kinds, value as? [String], "\(name).evidence", line: line)
            } else {
                XCTAssertEqual(answer[key] as? NSObject, value as? NSObject, "\(name).\(key)", line: line)
            }
        }
    }

    private func turnOn(_ owner: Browser) async throws {
        try await owner.call(.put, "/api/admin/features", try part("turnOn"))
    }

    func testTheRequestLifecycleMatchesTheSharedExamples() async throws {
        let examples = try examples
        XCTAssertEqual(examples["version"] as? Int, 2)
        var id = ""
        try await withHome(children: true) { owner, server, fake, _ in
            let kim = Browser(owner.client), alex = Browser(owner.client), robin = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await robin.join(try await owner.invite("Robin", role: "child"))
            try await kim.call(.post, "/api/requests", try self.part("new"), expect: 404)
            try await self.turnOn(owner)

            let made = try await kim.object(.post, "/api/requests", try self.part("new"))
            id = try XCTUnwrap(made["id"] as? String)
            try self.check(made, try self.part("afterNew"), "afterNew")
            // Sent twice, one request.
            let again = try await kim.object(.post, "/api/requests", try self.part("new"))
            XCTAssertEqual(again["id"] as? String, id)
            let changed = try self.part("duplicateChanged")
            try await kim.call(.post, "/api/requests", changed["body"] as? [String: Any], expect: changed["status"] as? Int ?? 0)
            let list = try await kim.call(.get, "/api/requests") as? [[String: Any]]
            XCTAssertEqual(list?.count, 1)

            let path = "/api/requests/\(id)", steps = path + "/steps"
            try self.check(try await kim.call(.patch, path, try self.part("edit")), try self.part("afterEdit"), "afterEdit")
            let stale = try self.part("staleEdit")
            try await kim.call(.patch, path, stale["body"] as? [String: Any], expect: stale["status"] as? Int ?? 0)
            try self.check(try await kim.call(.post, steps, try self.part("result")), try self.part("afterResult"), "afterResult")
            try self.check(try await kim.call(.post, steps, try self.part("fix")), try self.part("afterFix"), "afterFix")
            try self.check(try await kim.call(.post, steps, try self.part("stillBroken")), try self.part("afterStillBroken"), "afterStillBroken")
            let staleConfirmation = try self.part("staleConfirmation")
            try await kim.call(.post, steps, staleConfirmation["body"] as? [String: Any], expect: staleConfirmation["status"] as? Int ?? 0)
            try await kim.call(.post, steps, try self.part("secondFix"))
            try self.check(try await kim.call(.post, steps, try self.part("confirm")), try self.part("afterConfirm"), "afterConfirm")
            // Closed means closed.
            try await kim.call(.patch, path, ["version": 7, "nextStep": "More"], expect: 409)

            let cancelled = try self.part("cancelled")
            let porch = try await kim.object(.post, "/api/requests", try XCTUnwrap(cancelled["new"] as? [String: Any]))
            let porchID = try XCTUnwrap(porch["id"] as? String)
            try self.check(try await kim.call(.post, "/api/requests/\(porchID)/steps", cancelled["step"] as? [String: Any]),
                           try XCTUnwrap(cancelled["after"] as? [String: Any]), "cancelled")

            // Nobody else finds either of them, the owner included. A child is refused outright.
            for other in [alex, owner] {
                other.received = ""
                let theirs = try await other.call(.get, "/api/requests") as? [Any]
                XCTAssertEqual(theirs?.count, 0)
                try await other.call(.get, path, expect: 404)
                try await other.call(.patch, path, ["version": 7, "title": "Mine now"], expect: 404)
                try await other.call(.post, steps, ["version": 7, "step": "cancel"], expect: 404)
                try await other.call(.delete, path, expect: 404)
                for list in ["people", "usage", "activity"] where other === owner { try await other.call(.get, "/api/admin/" + list) }
                XCTAssertFalse(other.received.contains("tap") || other.received.contains("meetings"), other.received)
            }
            try await robin.call(.get, "/api/requests", expect: 403)
            try await robin.call(.get, path, expect: 403)
            let sent = await fake.requests
            XCTAssertEqual(sent, [], "no provider is asked about a request")
            _ = server
        }

        // After a restart the request is where it was, and nothing starts by itself.
        let restarted = try server()
        try await restarted.application().test(.router) { client in
            let kim = Browser(client)
            try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            try self.check(try await kim.call(.get, "/api/requests/\(id)"), try self.part("afterRestart"), "afterRestart")
            let list = try await kim.call(.get, "/api/requests") as? [[String: Any]]
            XCTAssertEqual(list?.map { $0["state"] as? String ?? "" }.sorted(), ["cancelled", "resolved"])
        }
    }

    func testOnlyTheReporterClosesItAndNothingElseDoes() async throws {
        try await withHome { owner, server, _, _ in
            try await self.turnOn(owner)
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account
            let store = try server.store.chats(of: sam)
            var request = try store.addRequest(RequestFields(title: "Kitchen tap dripping again", nextStep: nil, checkAt: nil, closing: nil, note: nil),
                                               submission: "unit-test-0001", chat: nil, by: sam.id)
            // A result, or a fix that someone else reports, leaves it waiting for the reporter.
            request = try store.takeStep(.result, on: request.id, version: request.version, text: "Run finished", by: sam.id)
            XCTAssertEqual(request.state, .open)
            let helper = UUID()
            request = try store.takeStep(.fix, on: request.id, version: request.version, text: "Fixed it", by: helper)
            XCTAssertEqual(request.state, .awaitingConfirmation)
            XCTAssertThrowsError(try store.takeStep(.confirm, on: request.id, version: request.version, text: nil, by: helper)) {
                XCTAssertEqual($0 as? HomeError, .notYours)
            }
            XCTAssertThrowsError(try store.takeStep(.cancel, on: request.id, version: request.version, text: nil, by: helper))
            XCTAssertEqual(try store.request(request.id).state, .awaitingConfirmation)
            // Two tabs: one change wins, the other is told to look again.
            XCTAssertThrowsError(try store.changeRequest(request.id, RequestFields(title: nil, nextStep: "a", checkAt: nil, closing: nil, note: nil), version: 1, by: sam.id)) {
                XCTAssertEqual($0 as? HomeError, ChatStore.staleRequest)
            }
            // Nothing changed, nothing saved.
            let same = try store.changeRequest(request.id, RequestFields(title: nil, nextStep: nil, checkAt: nil, closing: nil, note: nil), version: request.version, by: sam.id)
            // Saved times round to what JSON keeps, so the version and the history say whether it changed.
            XCTAssertEqual(same.version, request.version)
            XCTAssertEqual(same.evidence.count, request.evidence.count)
            // An open request can't be removed by a slip.
            XCTAssertThrowsError(try store.removeRequest(request.id))
            request = try store.takeStep(.confirm, on: request.id, version: request.version, text: nil, by: sam.id)
            XCTAssertEqual(request.state, .resolved)
            XCTAssertEqual(try store.removeRequest(request.id), [])

            // Checked words and times.
            for bad in [["title": ""], ["title": String(repeating: "a", count: 201)], ["title": "ok", "checkAt": "tomorrow"], ["title": "a\u{7}b"]] {
                try await owner.call(.post, "/api/requests", bad.merging(["submission": "bad-input-0001"]) { first, _ in first }, expect: 400)
            }
            try await owner.call(.post, "/api/requests", ["submission": "x", "title": "Too short a key"], expect: 400)
            // The chat it came from has to be one of theirs, and only its link is kept.
            try await owner.call(.post, "/api/requests", ["submission": "from-a-chat-0001", "title": "Tap", "chat": UUID().uuidString], expect: 404)
        }
    }

    func testTurningRequestsOffHidesThemAndKeepsThem() async throws {
        try await withHome { owner, _, _, _ in
            try await self.turnOn(owner)
            let made = try await owner.object(.post, "/api/requests", try self.part("new"))
            try await owner.call(.put, "/api/admin/features", ["requests": false])
            try await owner.call(.get, "/api/requests", expect: 404)
            try await owner.call(.get, "/api/requests/\(made["id"] as? String ?? "")", expect: 404)
            try await self.turnOn(owner)
            let list = try await owner.call(.get, "/api/requests") as? [Any]
            XCTAssertEqual(list?.count, 1)
        }
    }
}
