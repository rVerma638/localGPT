import Foundation
import XCTest
@testable import HomeServer

/// What a household turns on for itself.
final class FeatureTests: HomeTestCase {
    private func features(_ browser: Browser) async throws -> [String: Bool] {
        let view = try await browser.object(.get, "/api/features")
        return try XCTUnwrap(view as? [String: Bool])
    }

    func testEverythingStartsOffAndStaysAsAnAdminLeftIt() async throws {
        try await withHome { owner, server, _, _ in
            var now = try await self.features(owner)
            XCTAssertEqual(now, ["children": false, "questions": false, "requests": false, "devices": false])
            XCTAssertFalse(server.childAccounts || server.runsPromptTasks)

            let alex = Browser(owner.client), kim = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await kim.join(try await owner.invite("Kim"))
            try await kim.call(.put, "/api/admin/features", ["children": true], expect: 403)
            // Only what is named changes.
            try await alex.call(.put, "/api/admin/features", ["children": true])
            try await alex.call(.put, "/api/admin/features", ["children": true])
            now = try await self.features(kim)
            XCTAssertEqual(now, ["children": true, "questions": false, "requests": false, "devices": false])
            let events = try server.store.events().filter { $0.kind == .featureOn }
            XCTAssertEqual(events.map(\.subject), ["children"])
            XCTAssertEqual(events.map(\.actor), ["Alex"])

            let later = try HomeServer(folder: self.folder, key: self.key)
            XCTAssertTrue(later.childAccounts)
            XCTAssertFalse(later.runsPromptTasks)
        }
    }

    func testATestsStartingValueDoesNotUndoADecision() throws {
        let store = try HomeStore(folder: folder, key: key)
        try store.db.locked { try store.set("feature/questions", to: "off") }
        try store.start(with: [.questions, .children])
        XCTAssertFalse(try store.isOn(.questions))
        XCTAssertTrue(try store.isOn(.children))
    }

    func testAChildKeepsTheAccountButAsksNothingWhileItIsOff() async throws {
        try await withHome(children: true) { owner, server, fake, provider in
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            try await owner.call(.put, "/api/admin/features", ["children": false])
            try await robin.call(.get, "/api/chats")
            try await robin.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"], expect: 403)
            try await owner.call(.post, "/api/admin/people", ["name": "Jo", "role": "child"], expect: 403)
            // Also in the last step before anything is sent.
            let id = try XCTUnwrap(try server.store.people().first { $0.name == "Robin" }).id, chosen = try XCTUnwrap(UUID(uuidString: provider))
            XCTAssertThrowsError(try server.store.db.locked { try server.store.checkChild(id, ModelChoice(provider: chosen, model: "small"), now: Date()) }) {
                XCTAssertEqual($0 as? HomeError, .childrenOff)
            }
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
        }
    }
}
