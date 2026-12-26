import Foundation
import XCTest
@testable import HomeServer

/// Models a provider lists against models that have answered, with lists and errors shaped like NVIDIA's. All are made up.
final class ModelStandingTests: HomeTestCase {
    private func choices(_ browser: Browser) async throws -> [String: String] {
        let list = try await browser.call(.get, "/api/models") as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: list.map { ($0["model"] as? String ?? "", $0["standing"] as? String ?? "") })
    }

    @discardableResult
    private func test(_ model: String, _ browser: Browser, _ provider: String) async throws -> String {
        let result = try await browser.object(.post, "/api/admin/providers/\(provider)/test", ["model": model])
        return result["message"] as? String ?? ""
    }

    func testEachModelShowsWhatIsKnownAboutIt() async throws {
        try await withHome { browser, _, fake, id in
            await fake.list(["maker/answers-8b", "maker/untried-8b", "maker/retired-8b", "maker/odd-8b", "maker/off-8b", "maker/embedqa-1b"])
            try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
            for model in ["maker/answers-8b", "maker/untried-8b", "maker/retired-8b", "maker/odd-8b"] {
                try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": model, "enabled": true])
            }
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "small", "enabled": false])
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "maker/embedqa-1b", "enabled": true], expect: 400)
            var known = try await self.choices(browser)
            XCTAssertEqual(Set(known.values), ["unknown"], "a list proves nothing")
            let nothing = await fake.requests.count
            XCTAssertEqual(nothing, 0, "no test is sent unless someone asks")

            try await self.test("maker/answers-8b", browser, id)
            await fake.fail(404, #"{"status":404,"title":"Not Found","detail":"Function 'made-up': Not found for account 'made-up'"}"#)
            let missing = try await self.test("maker/retired-8b", browser, id)
            XCTAssertTrue(missing.contains("Choose another model"))
            await fake.fail(400, #"{"error":{"code":"unsupported_parameter"}}"#)
            let odd = try await self.test("maker/odd-8b", browser, id)
            XCTAssertTrue(odd.contains("Choose another model"))
            await fake.fail(nil)
            known = try await self.choices(browser)
            XCTAssertEqual(known, ["maker/answers-8b": "working", "maker/untried-8b": "unknown", "maker/retired-8b": "unavailable", "maker/odd-8b": "unsupported"])
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 3, "a failed test is neither repeated nor sent to another model")
            XCTAssertFalse(browser.received.contains("made-up"))
        }
    }

    func testAnotherListKeepsWhatWasLearned() async throws {
        try await withHome { browser, _, fake, id in
            func trials() async throws -> [String: Int] {
                let list = try await browser.call(.get, "/api/admin/providers") as? [[String: Any]]
                let models = try XCTUnwrap(list?.first?["models"] as? [[String: Any]])
                return Dictionary(uniqueKeysWithValues: models.map { ($0["id"] as? String ?? "", $0["trial"] as? Int ?? -1) })
            }
            // "large" is off, so only a test has used it.
            await fake.fail(404)
            try await self.test("large", browser, id)
            await fake.fail(nil)
            try await self.test("small", browser, id)
            try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
            var known = try await trials()
            XCTAssertEqual(known, ["small": 1, "large": 2])
            // One that is off and no longer listed goes. When it is listed again later, it starts afresh.
            await fake.list(["small"])
            try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
            known = try await trials()
            XCTAssertEqual(known, ["small": 1])
            await fake.list(["small", "large"])
            try await browser.call(.post, "/api/admin/providers/\(id)/refresh", [:])
            known = try await trials()
            XCTAssertEqual(known, ["small": 1, "large": 0])
        }
    }

    func testAModelThatIsOffOrGoneIsNeverReplaced() async throws {
        try await withHome { browser, _, fake, id in
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "large", "enabled": true])
            try await browser.call(.put, "/api/models/preferred", ["provider": id, "model": "small"], expect: 204)
            let chat = try await browser.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "Hi"])
            let chatID = try XCTUnwrap(chat["id"] as? String)
            _ = try await browser.finishedReply(in: chatID)
            func refusal() async throws -> String {
                let reply = try await browser.call(.post, "/api/messages", ["chat": chatID, "text": "Again"], expect: 404)
                return (reply as? [String: Any])?["error"] as? String ?? ""
            }
            func standing() async throws -> String? { try await browser.object(.get, "/api/chats/\(chatID)")["standing"] as? String }
            var known = try await standing()
            XCTAssertEqual(known, "working")

            // Another model works, but the message doesn't go there.
            try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "small", "enabled": false])
            var said = try await refusal()
            XCTAssertTrue(said.contains("turned off"), said)
            known = try await standing()
            XCTAssertEqual(known, "off")
            var offered = try await self.choices(browser)
            XCTAssertEqual(offered, ["large": "unknown", "small": "off"])

            try await browser.call(.delete, "/api/admin/providers/\(id)", expect: 204)
            said = try await refusal()
            XCTAssertTrue(said.contains("removed"), said)
            known = try await standing()
            XCTAssertEqual(known, "removed")
            offered = try await self.choices(browser)
            XCTAssertEqual(offered, ["small": "removed"])
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)
        }
    }

    func testAnswersThatAreNotAChatAreRecognized() async throws {
        let client = ProviderClient(provider: Provider(id: UUID(), name: "Fake", kind: .compatible, address: URL(string: "https://example.com/v1")!, key: secret))
        func outcome(_ chunks: [String], breaks: Bool = false) async -> ProviderFailure? {
            let (body, output) = AsyncThrowingStream<Data, Error>.makeStream()
            for chunk in chunks { output.yield(Data(chunk.utf8)) }
            output.finish(throwing: breaks ? ProviderFailure.interrupted : nil)
            do { _ = try await client.read(body) { _ in }; return nil } catch { return error as? ProviderFailure }
        }
        let embedding = #"{"object":"list","data":[{"embedding":[0.1,0.2]}]}"#
        var found = await outcome([embedding])
        XCTAssertEqual(found, .format)
        // A connection that broke, or closed before it sent anything, says nothing about the model.
        found = await outcome([embedding], breaks: true)
        XCTAssertEqual(found, .interrupted)
        found = await outcome([])
        XCTAssertEqual(found, .interrupted)
        found = await outcome(["data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n"])
        XCTAssertEqual(found, .interrupted)
        // Errors inside a reply carry the status as a number.
        for (code, failure) in [(404, ProviderFailure.model), (400, .rejected), (503, .unavailable), (7, .unavailable)] {
            found = await outcome(["data: {\"error\":{\"message\":\"m\",\"type\":\"made up\",\"code\":\(code)}}\n\n"])
            XCTAssertEqual(found, failure)
        }
        XCTAssertEqual(ProviderSign.testFailed(.format).trial, .incompatible)
        XCTAssertNil(ProviderSign.failed(.format).trial, "one chat doesn't decide")
        XCTAssertNil(ProviderSign.testFailed(.interrupted).trial)
    }

    func testNvidiasDocumentedModelsAreAHintAndNotAProof() throws {
        let server = try server()
        let provider = Provider(id: UUID(), name: "NVIDIA", kind: .compatible, address: URL(string: "https://integrate.api.nvidia.com/v1")!, key: secret)
        let list = #"""
        {"object":"list","data":[
         {"id":"meta/llama-3.1-8b-instruct","object":"model","created":735790403,"owned_by":"meta","root":"meta/llama-3.1-8b-instruct","parent":null},
         {"id":"nvidia/nv-embedqa-e5-v5","object":"model","created":735790403,"owned_by":"nvidia"},
         {"id":"baai/bge-m3","object":"model","created":735790403,"owned_by":"baai"},
         {"id":"maker/new-chat-9b","object":"model","created":735790403,"owned_by":"maker"},
         {"id":"meta/llama-3.1-8b-instruct","object":"model","created":735790403,"owned_by":"meta"}]}
        """#
        try server.store.add(provider)
        try server.store.refresh(try ProviderClient.models(Data(list.utf8)), of: provider.id)
        try server.store.record(.listed, of: provider)
        let view = try server.view(provider)
        XCTAssertEqual(view.documented, ["meta/llama-3.1-8b-instruct"])
        XCTAssertEqual(view.models.filter(\.canChat).map(\.id), ["maker/new-chat-9b", "meta/llama-3.1-8b-instruct"])
        XCTAssertTrue(view.models.allSatisfy { !$0.enabled && $0.trial == .untried })
        XCTAssertFalse(view.keyProven)
    }
}
