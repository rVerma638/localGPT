import Foundation
import XCTest
@testable import HomeServer

/// A made-up home with a child's account, for every test about what a child may ask.
class ChildCase: HomeTestCase {
    static func topic(_ id: String) -> ChildTopic { ChildGuide.standard.topics.first { $0.id == id }! }

    struct Family {
        let owner: Browser
        let robin: Browser
        let child: UUID
        let server: HomeServer
        let fake: FakeProvider
        let provider: String

        static let always = Array(repeating: ["from": 0, "to": 1440], count: 7)

        var path: String { "/api/admin/people/\(child)/rules" }
        func small() -> [String: Any] { ["provider": provider, "model": "small"] }

        @discardableResult
        func rules(_ change: [String: Any], expect status: Int = 200) async throws -> [String: Any] {
            try await owner.call(.patch, path, change, expect: status) as? [String: Any] ?? [:]
        }

        /// Reads the note and says yes to it, as a parent's page does.
        func confirm() async throws {
            let view = try await owner.object(.get, path)
            let provider = try XCTUnwrap((view["providers"] as? [[String: Any]])?.first)
            try await owner.call(.put, "/api/admin/providers/\(self.provider)/children", ["fingerprint": provider["fingerprint"] as? String ?? ""])
        }

        @discardableResult
        func ask(_ text: String, chat: String? = nil, expect status: Int = 200) async throws -> [String: Any] {
            let form: [String: Any] = chat.map { ["chat": $0, "text": text] } ?? small().merging(["text": text]) { $1 }
            return try await robin.call(.post, "/api/messages", form, expect: status) as? [String: Any] ?? [:]
        }

        func sent() async -> Int { await fake.requests.count }
    }

    /// `ready` also lets the child ask the "small" model.
    func withChild(ready: Bool = true, tasks: Bool = false, _ body: @escaping (Family) async throws -> Void) async throws {
        try await withHome(tasks: tasks, children: true) { owner, server, fake, provider in
            let robin = Browser(owner.client)
            try await robin.join(try await owner.invite("Robin", role: "child"))
            let child = try XCTUnwrap(try server.store.account(named: "Robin")).account.id
            let family = Family(owner: owner, robin: robin, child: child, server: server, fake: fake, provider: provider)
            // The clock on the wall must not decide how a test ends.
            try await family.rules(["hours": ["days": Family.always], "daily": [String: Int]()])
            if ready {
                try await family.confirm()
                try await family.rules(["models": [family.small()]])
            }
            try await body(family)
        }
    }
}

final class ChildModelTests: ChildCase {
    func testAModelNeedsAConfirmedProviderAndAParentsPick() async throws {
        try await withChild(ready: false) { home in
            try await home.ask("Hi", expect: 403)
            // Neither step is enough by itself.
            try await home.rules(["models": [home.small()]], expect: 409)
            try await home.owner.call(.put, "/api/admin/providers/\(home.provider)/children", ["fingerprint": "another note"], expect: 409)
            try await home.confirm()
            try await home.ask("Hi", expect: 403)
            for wrong in ["large", "made-up"] { try await home.rules(["models": [["provider": home.provider, "model": wrong]]], expect: 404) }
            try await home.rules(["models": [["provider": UUID().uuidString, "model": "small"]]], expect: 404)
            let sent = await home.sent()
            XCTAssertEqual(sent, 0)

            try await home.rules(["models": [home.small(), home.small()]])
            let models = try await home.robin.call(.get, "/api/models") as? [[String: Any]]
            XCTAssertEqual(models?.compactMap { $0["model"] as? String }, ["small"])
            let chat = try await home.ask("Hi")
            let reply = try await home.robin.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            XCTAssertEqual(reply["text"] as? String, "Hello there")
            // Everything else stays closed.
            for path in ["files", "projects", "tasks", "digests", "memory", "demo"] { try await home.robin.call(.get, "/api/" + path, expect: 403) }
        }
    }

    func testNoOtherWayLeadsToAModelThatIsNotAllowed() async throws {
        try await withChild { home in
            try await home.owner.call(.put, "/api/admin/providers/\(home.provider)/models", ["model": "large", "enabled": true])
            let models = try await home.robin.call(.get, "/api/models") as? [[String: Any]]
            XCTAssertEqual(models?.compactMap { $0["model"] as? String }, ["small"], "a model for adults isn't even named")
            let large: [String: Any] = ["provider": home.provider, "model": "large"]
            try await home.robin.call(.post, "/api/messages", large.merging(["text": "Hi"]) { $1 }, expect: 403)
            try await home.robin.call(.put, "/api/models/preferred", large, expect: 403)
            try await home.robin.call(.post, "/api/messages", ["provider": Demo.id.uuidString, "model": Demo.model, "text": "Hi"], expect: 403)
            try await home.robin.call(.post, "/api/messages", home.small().merging(["text": "Hi", "files": [UUID().uuidString]]) { $1 }, expect: 403)
            try await home.robin.call(.post, "/api/messages", home.small().merging(["text": "Hi", "project": UUID().uuidString]) { $1 }, expect: 404)
            // An earlier chat with a model that is no longer allowed.
            let account = Account(id: home.child, name: "Robin", role: .child)
            let provider = try XCTUnwrap(UUID(uuidString: home.provider))
            let old = try home.server.store.chats(of: account).create(provider: provider, named: "Fake", model: "large", prompt: "Before")
            try await home.ask("Go on", chat: old.id.uuidString, expect: 403)
            let view = try await home.robin.object(.get, "/api/chats/\(old.id)")
            XCTAssertEqual(view["available"] as? Bool, false)
            let sent = await home.sent()
            XCTAssertEqual(sent, 0)
        }
    }

    /// The booking is the last gate. It refuses whatever led there.
    func testTheBookingRefusesAChildByItself() async throws {
        try await withChild { home in
            let store = home.server.store
            let provider = try XCTUnwrap(try store.providers().first)
            XCTAssertThrowsError(try store.reserve(for: home.child, provider: provider, model: "large", bytes: 10, output: 10)) {
                XCTAssertEqual($0 as? HomeError, .childModel)
            }
            let task = PromptTask(id: UUID(), name: "Daily", prompt: "Hi", choice: ModelChoice(provider: provider.id, model: "small"), provider: "Fake", files: [],
                                  timing: Recurrence(rule: .daily(hour: 8, minute: 0), zoneID: "UTC", missed: .withinHour), budget: TaskBudget(tokens: 1000, money: nil), first: Date(), processed: nil, state: .active)
            XCTAssertThrowsError(try store.reserve(for: home.child, provider: provider, model: "small", bytes: 10, output: 10, task: task)) {
                XCTAssertEqual($0 as? HomeError, .childChat, "scheduled questions aren't for children")
            }
            XCTAssertNoThrow(try store.reserve(for: home.child, provider: provider, model: "small", bytes: 10, output: 10))
        }
    }

    func testAChangeCountsFromTheNextQuestion() async throws {
        try await withChild { home in
            let chat = try await home.ask("Hi"), id = try XCTUnwrap(chat["id"] as? String)
            _ = try await home.robin.finishedReply(in: id)
            func check(_ allowed: Bool, _ why: String) async throws {
                let before = await home.sent()
                try await home.ask("Again", chat: id, expect: allowed ? 200 : 403)
                if allowed { _ = try await home.robin.finishedReply(in: id) }
                let after = await home.sent()
                XCTAssertEqual(after - before, allowed ? 1 : 0, why)
            }
            try await home.rules(["models": [Any]()])
            try await check(false, "the pick was taken back")
            try await home.rules(["models": [home.small()]])
            try await check(true, "and given again")
            try await home.owner.call(.delete, "/api/admin/providers/\(home.provider)/children")
            try await check(false, "the provider was stopped for children")
            try await home.confirm()
            try await check(true, "the earlier picks count again")
            try await home.owner.call(.put, "/api/admin/providers/\(home.provider)/models", ["model": "small", "enabled": false])
            try await check(false, "it is off for everyone")
            let events = try await home.owner.call(.get, "/api/admin/activity") as? [[String: Any]] ?? []
            XCTAssertEqual(events.compactMap { $0["kind"] as? String }.filter { $0.hasPrefix("childProvider") }, ["childProviderOn", "childProviderOff", "childProviderOn"])
        }
    }

    func testAnotherKeyAsksForAnotherYes() async throws {
        try await withChild { home in
            let store = home.server.store, old = try XCTUnwrap(try store.providers().first)
            func changed(name: String, key: String) -> Provider { Provider(id: old.id, name: name, kind: old.kind, address: old.address, key: key) }
            let renamed = changed(name: "Renamed", key: old.key)
            try store.replace(old, with: renamed)
            XCTAssertNotNil(try store.confirmation(of: renamed))
            let other = changed(name: "Renamed", key: "another-synthetic-key")
            try store.replace(renamed, with: other)
            XCTAssertNil(try store.confirmation(of: other), "the new key can belong to an account with other terms")
            try await home.ask("Hi", expect: 403)
        }
    }

    func testAModelThatSearchesTheWebNeedsInternet() async throws {
        try await withChild { home in
            let searching: [String: Any] = ["provider": home.provider, "model": "tiny-search-preview"]
            try await home.owner.call(.put, "/api/admin/providers/\(home.provider)/models", ["model": "tiny-search-preview", "enabled": true])
            try await home.rules(["models": [searching]])
            try await home.robin.call(.post, "/api/messages", searching.merging(["text": "Hi"]) { $1 }, expect: 403)
            try await home.rules(["internet": true])
            try await home.robin.call(.post, "/api/messages", searching.merging(["text": "Hi"]) { $1 })
        }
        for id in ["gpt-4o-search-preview", "sonar-pro", "some/model:online", "o4-mini-deep-research"] { XCTAssertTrue(ProviderRules.searchesWeb(id), id) }
        for id in ["gpt-5", "claude-sonnet-5-6", "nemotron-research-8b", "small"] { XCTAssertFalse(ProviderRules.searchesWeb(id), id) }
    }

    func testEachProviderHasANote() throws {
        func terms(_ address: String) throws -> ProviderTerms {
            ProviderTerms.of(Provider(id: UUID(), name: "x", kind: .compatible, address: try XCTUnwrap(URL(string: address)), key: secret))
        }
        XCTAssertEqual(try terms("https://generativelanguage.googleapis.com/v1beta/openai").advice, .against)
        XCTAssertEqual(try terms("https://integrate.api.nvidia.com/v1").advice, .against)
        XCTAssertEqual(try terms("https://api.openai.com/v1").advice, .against)
        XCTAssertEqual(try terms("https://api.anthropic.com/v1").advice, .withCare)
        XCTAssertEqual(try terms("http://127.0.0.1:1234/v1").advice, .atHome)
        XCTAssertEqual(try terms("https://notopenai.com/v1").advice, .unknown)
        XCTAssertNotEqual(try terms("https://api.openai.com/v1").fingerprint, try terms("https://api.anthropic.com/v1").fingerprint)
    }

    /// An account from a build that had child accounts, opened by one that has them turned off.
    func testAnAppWithoutChildAccountsSendsNothing() async throws {
        try await withHome { owner, server, fake, provider in
            let store = server.store, sam = try XCTUnwrap(try store.account(named: "Sam")).account, id = try XCTUnwrap(UUID(uuidString: provider))
            let password = try PasswordHash("a family password")
            let account = try store.db.locked { try store.insert(name: "Robin", role: .child, status: .active, password: password) }
            try store.confirmTerms(of: id, fingerprint: ProviderTerms.of(try store.provider(id)).fingerprint, by: sam.id)
            try store.changeRules(of: account.id, by: sam.id) { $0.models = [ModelChoice(provider: id, model: "small")] }
            let robin = Browser(owner.client)
            robin.session = try store.createSession(for: account, password: password)
            try await robin.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"], expect: 403)
            let models = try await robin.call(.get, "/api/models") as? [Any]
            XCTAssertEqual(models?.count, 0)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
        }
    }
}
