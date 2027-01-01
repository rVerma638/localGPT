import Foundation
import XCTest
@testable import HomeServer

/// Provider status, the model test, each person's preferred model and token counts, against a made-up provider.
final class ProviderHealthTests: HomeTestCase {
    private func provider(_ browser: Browser) async throws -> [String: Any] {
        let list = try await browser.call(.get, "/api/admin/providers") as? [[String: Any]]
        return try XCTUnwrap(list?.first)
    }

    private func health(_ browser: Browser) async throws -> [String: Any] {
        let found = try await provider(browser)
        return try XCTUnwrap(found["health"] as? [String: Any])
    }

    private func trial(_ browser: Browser, _ model: String) async throws -> Int? {
        let models = try await provider(browser)["models"] as? [[String: Any]]
        return models?.first { $0["id"] as? String == model }?["trial"] as? Int
    }

    func testAListedModelProvesNothingUntilOneAnswers() async throws {
        try await withHome { browser, _, _, id in
            var found = try await self.provider(browser)
            XCTAssertNotNil((found["health"] as? [String: Any])?["connected"])
            XCTAssertEqual(found["keyProven"] as? Bool, false)
            let result = try await browser.object(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            XCTAssertEqual(result["worked"] as? Bool, true)
            found = try await self.provider(browser)
            XCTAssertEqual(found["keyProven"] as? Bool, true)
            let trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 1)
        }
    }

    func testAFailedCheckIsRememberedAndAReplyClearsIt() async throws {
        try await withHome { browser, _, fake, id in
            for (status, body, problem) in [(401, "{}", "key"), (402, "{}", "billing"), (429, "{}", "limit"), (503, "{}", "unavailable")] {
                await fake.fail(status, body)
                let result = try await browser.object(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
                XCTAssertEqual(result["worked"] as? Bool, false)
                let health = try await self.health(browser)
                XCTAssertEqual(health["problem"] as? String, problem)
                XCTAssertNotNil(health["connected"], "the last success is still shown")
                let trial = try await self.trial(browser, "small")
                XCTAssertNotEqual(trial, 2, "the provider's trouble says nothing about the model")
                XCTAssertNotEqual(trial, 3, "the provider's trouble says nothing about the model")
                await fake.fail(nil)
                try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
                let later = try await self.health(browser)
                XCTAssertNil(later["problem"])
            }
        }
    }

    func testAListClearsNoKeyOrCreditProblem() async throws {
        try await withHome { browser, _, fake, id in
            func check() async throws -> (problem: String?, proven: Bool?) {
                try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
                let found = try await self.provider(browser)
                return ((found["health"] as? [String: Any])?["problem"] as? String, found["keyProven"] as? Bool)
            }
            func test(_ status: Int?) async throws {
                await fake.fail(status)
                try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
                await fake.fail(nil)
            }
            try await test(nil)
            // The provider lists its models whatever the key.
            for (status, problem, proven) in [(401, "key", false), (402, "billing", false)] {
                try await test(status)
                let found = try await check()
                XCTAssertEqual(found.problem, problem)
                XCTAssertEqual(found.proven, proven)
                // An outage in between doesn't hide it, or the next list would clear it.
                try await test(503)
                let later = try await check()
                XCTAssertEqual(later.problem, problem)
            }
            try await test(nil)
            var found = try await check()
            XCTAssertNil(found.problem)
            XCTAssertEqual(found.proven, true)
            try await test(503)
            found = try await check()
            XCTAssertNil(found.problem, "a list does show that an outage is over")
            XCTAssertEqual(found.proven, true)
        }
    }

    func testAKeyThatWasTurnedDownIsNotProvenByAList() throws {
        var health = ProviderHealth()
        let now = Date(timeIntervalSince1970: 1_767_268_800)
        health.note(.listed, now: now)
        XCTAssertTrue(health.provesKey(of: .openAI), "OpenAI checks the key first")
        XCTAssertFalse(health.provesKey(of: .compatible))
        health.note(.failed(.key), now: now)
        health.note(.listed, now: now)
        XCTAssertFalse(health.provesKey(of: .openAI))
        health.note(.replied, now: now)
        XCTAssertTrue(health.provesKey(of: .openAI))
        XCTAssertNil(health.problem)
    }

    func testOnlyATestCanCallAModelIncompatible() async throws {
        try await withHome { browser, _, fake, id in
            await fake.fail(400, #"{"error":{"code":"unsupported_parameter"}}"#)
            let chat = try await browser.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "Hi"])
            _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            var trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 0)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 3)
            await fake.fail(404)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 2)
            let health = try await self.health(browser)
            XCTAssertNil(health["problem"], "one model's trouble isn't the provider's")
        }
    }

    func testAPlainRejectionProvesNothingAboutAModel() async throws {
        try await withHome { browser, _, fake, id in
            // Anthropic answers this way at a spending limit someone set.
            await fake.fail(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"m"}}"#)
            var result = try await browser.object(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            XCTAssertEqual(result["worked"] as? Bool, false)
            XCTAssertTrue((result["message"] as? String ?? "").contains("turned down the request"))
            var trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 0)
            await fake.fail(nil)
            result = try await browser.object(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            XCTAssertEqual(result["worked"] as? Bool, true)
            await fake.fail(400)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 1, "a model that worked keeps its label")
        }
    }

    func testAModelTheKeyMayNotUseIsNotAKeyProblem() async throws {
        try await withHome { browser, _, fake, id in
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            await fake.fail(403)
            let chat = try await browser.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "Hi"])
            _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            var trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 1, "one chat can be refused for what it asked")
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "large"])
            trial = try await self.trial(browser, "large")
            XCTAssertEqual(trial, 2)
            trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 1)
            let found = try await self.provider(browser)
            XCTAssertNil((found["health"] as? [String: Any])?["problem"])
            XCTAssertEqual(found["keyProven"] as? Bool, true)
            // It doesn't hide a key that really was turned down.
            await fake.fail(401)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            await fake.fail(403)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            let health = try await self.health(browser)
            XCTAssertEqual(health["problem"] as? String, "key")
        }
    }

    func testAModelThatRunsOutOfRoomIsNotCalledIncompatible() async throws {
        try await withHome { browser, _, fake, id in
            await fake.silent("length")
            let result = try await browser.object(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            XCTAssertEqual(result["worked"] as? Bool, false)
            XCTAssertTrue((result["message"] as? String ?? "").contains("length limit"))
            var trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 0)
            let found = try await self.provider(browser)
            XCTAssertEqual(found["keyProven"] as? Bool, true, "the provider ran the model")
            // An empty reply that finished normally is still a clear no.
            await fake.silent("stop")
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            trial = try await self.trial(browser, "small")
            XCTAssertEqual(trial, 3)
        }
    }

    func testATestSendsOneMessageAndIsCounted() async throws {
        try await withHome { browser, _, fake, id in
            let before = await fake.requests.count
            XCTAssertEqual(before, 0, "adding a provider and turning on a model send nothing")
            try await browser.call(.put, "/api/admin/instructions", ["text": "Private house rules"])
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            let sent = await fake.requests
            XCTAssertEqual(sent.count, 1)
            XCTAssertFalse(sent[0].contains("Private house rules"))
            let usage = try await browser.object(.get, "/api/usage")
            XCTAssertEqual((usage["used"] as? [String: Any])?["output"] as? Int, 2)
            // A failed test is never repeated.
            await fake.fail(503)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
            let after = await fake.requests.count
            XCTAssertEqual(after, 2)
        }
    }

    func testOnlyAdminsCanTestAndOnlyListedChatModels() async throws {
        try await withHome { browser, server, fake, id in
            await fake.list(["small", "text-embedding-1"])
            try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "text-embedding-1"], expect: 400)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "unknown"], expect: 404)
            let member = Browser(browser.client)
            try await member.join(try await browser.invite("Kim"))
            try await member.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"], expect: 403)
            let owner = try XCTUnwrap(try server.store.account(named: "sam")?.account)
            try server.store.setLimit(0, of: owner.id, by: owner.id)
            try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"], expect: 403)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
        }
    }

    func testTheSameTestIsNotPaidForTwice() async throws {
        let desk = ModelTestDesk()
        let choice = ModelChoice(provider: UUID(), model: "small")
        try await desk.begin(choice)
        do {
            try await desk.begin(choice)
            XCTFail("The second test should wait.")
        } catch { XCTAssertTrue(error is HomeError) }
        try await desk.begin(ModelChoice(provider: choice.provider, model: "large"))
        await desk.end(choice)
        try await desk.begin(choice)
    }

    func testANewKeyForgetsTheProvidersPast() throws {
        let store = try HomeStore(folder: folder, key: key)
        let old = Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "https://example.com/v1")!, key: secret)
        let new = Provider(id: old.id, name: old.name, kind: old.kind, address: old.address, key: "another-synthetic-key")
        try store.add(old)
        try store.setModel("small", enabled: true, of: old.id)
        try store.record(.testFailed(.unsupported), for: "small", of: old)
        try store.record(.replied, for: "small", of: old)
        try store.record(.failed(.key), of: old)
        XCTAssertEqual(try store.health(of: old.id).problem, .key)
        try store.replace(old, with: new)
        XCTAssertEqual(try store.health(of: old.id), ProviderHealth())
        // An answer to the old key arrives late.
        try store.record(.replied, for: "small", of: old)
        XCTAssertEqual(try store.health(of: old.id), ProviderHealth())
        XCTAssertEqual(try store.models(of: old.id).map(\.trial), [.untried])
        try store.record(.listed, of: new)
        try store.deleteProvider(old.id)
        XCTAssertEqual(try store.health(of: old.id), ProviderHealth())
    }

    func testEachPersonKeepsTheirOwnModel() async throws {
        try await withHome { browser, _, _, id in
            func preferred(_ browser: Browser) async throws -> [String] {
                let models = try await browser.call(.get, "/api/models") as? [[String: Any]] ?? []
                return models.filter { $0["preferred"] as? Bool == true && $0["available"] as? Bool == true }.compactMap { $0["model"] as? String }
            }
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "large", "enabled": true])
            let member = Browser(browser.client)
            try await member.join(try await browser.invite("Kim"))
            try await browser.call(.put, "/api/models/preferred", ["provider": id, "model": "large"], expect: 204)
            var mine = try await preferred(browser), theirs = try await preferred(member)
            XCTAssertEqual(mine, ["large"])
            XCTAssertEqual(theirs, [])
            try await member.call(.put, "/api/models/preferred", ["provider": id, "model": "small"], expect: 204)
            (mine, theirs) = (try await preferred(browser), try await preferred(member))
            XCTAssertEqual(mine, ["large"])
            XCTAssertEqual(theirs, ["small"])
            try await member.call(.put, "/api/models/preferred", ["provider": id, "model": "not-on"], expect: 404)
            member.session = nil
            try await member.call(.put, "/api/models/preferred", ["provider": id, "model": "small"], expect: 401)
            // A model that is turned off is no longer offered to anyone.
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "large", "enabled": false])
            mine = try await preferred(browser)
            XCTAssertEqual(mine, [])
            // Its owner is still told which one it was, also after the provider is removed.
            func gone(_ browser: Browser) async throws -> [String] {
                let models = try await browser.call(.get, "/api/models") as? [[String: Any]] ?? []
                return models.filter { $0["available"] as? Bool == false }.compactMap { $0["model"] as? String }
            }
            member.session = nil
            try await member.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            var lost = try await gone(browser)
            XCTAssertEqual(lost, ["large"])
            lost = try await gone(member)
            XCTAssertEqual(lost, [], "a choice that is still on is not gone")
            try await browser.call(.delete, "/api/admin/providers/\(id)", expect: 204)
            lost = try await gone(member)
            XCTAssertEqual(lost, ["small"])
        }
    }

    func testRepliesSayWhatTheProviderCounted() async throws {
        try await withHome { browser, _, fake, id in
            let chat = try await browser.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "Hi"])
            let chatID = try XCTUnwrap(chat["id"] as? String)
            let reply = try await browser.finishedReply(in: chatID)
            XCTAssertEqual(reply["usage"] as? [String: Int], ["input": 11, "output": 2])
            await fake.fail(429, "{}", wait: 45)
            try await browser.call(.post, "/api/messages", ["chat": chatID, "text": "Again"])
            let failed = try await browser.finishedReply(in: chatID)
            XCTAssertNil(failed["usage"], "no counts means none are shown")
            XCTAssertTrue((failed["note"] as? String ?? "").contains("45 seconds"))
        }
    }

    func testNothingAProviderSaysOrAKeyReachesABrowser() async throws {
        try await withHome { browser, _, fake, id in
            let words = "private words from the provider"
            for status in [400, 401, 402, 403, 404, 422, 429, 500, 503] {
                await fake.fail(status, #"{"error":{"message":"\#(words) \#(secret)","code":"\#(words)","type":"\#(secret)"}}"#)
                try await browser.call(.post, "/api/admin/providers/\(id)/test", ["model": "small"])
                let chat = try await browser.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "Hi"])
                _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            }
            try await browser.call(.get, "/api/admin/providers")
            try await browser.call(.get, "/api/admin/activity")
            XCTAssertFalse(browser.received.contains(secret))
            XCTAssertFalse(browser.received.contains(words))
        }
    }

    /// A model on this Mac has no account, credit or internet connection that could be wrong.
    func testAModelOnThisMacIsExplainedInItsOwnWay() async throws {
        try await withHome { owner, _, fake, provider in
            func note(_ text: String) async throws -> String {
                let chat = try await owner.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": text])
                let reply = try await owner.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
                return reply["note"] as? String ?? ""
            }
            // llama.cpp answers this way while it loads.
            await fake.fail(503, #"{"error":{"code":503,"message":"Loading model","type":"unavailable_error"}}"#)
            var said = try await note("Hi")
            XCTAssertTrue(said.contains("may still be loading"), said)
            await fake.fail(404)
            said = try await note("Hi")
            XCTAssertTrue(said.contains("doesn’t have this model"), said)
            await fake.fail(400)
            said = try await note("Hi")
            XCTAssertTrue(said.contains("no model is loaded"), said)
            let tested = try await owner.object(.post, "/api/admin/providers/\(provider)/test", ["model": "small"])
            XCTAssertTrue((tested["message"] as? String ?? "").contains("no model is loaded"), "\(tested)")
            await fake.fail(nil)
            // Nothing runs at this port.
            let problem = try await owner.call(.post, "/api/admin/providers", ["name": "Ollama", "kind": "compatible", "address": "http://127.0.0.1:9/v1", "key": ""], expect: 400)
            XCTAssertTrue(((problem as? [String: Any])?["error"] as? String ?? "").contains("“Ollama” isn’t answering on this Mac"), "\(String(describing: problem))")
        }
        // A service elsewhere keeps its words.
        let away = ProviderClient(provider: Provider(id: UUID(), name: "Away", kind: .compatible, address: try XCTUnwrap(URL(string: "https://example.com/v1")), key: ""))
        XCTAssertEqual(away.words(for: .connection), ProviderFailure.connection.localizedDescription)
    }
}
