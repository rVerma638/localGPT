import ChatCore
import Foundation
import XCTest
@testable import HomeServer

final class ProviderClientTests: XCTestCase {
    func testOnlyRequestsThatCannotHaveArrivedAreFree() {
        for code in [URLError.Code.cannotFindHost, .cannotConnectToHost, .notConnectedToInternet] {
            XCTAssertEqual(ProviderTransport.Receiver.failure(URLError(code)), .connection)
        }
        for code in [URLError.Code.timedOut, .networkConnectionLost, .badServerResponse] {
            XCTAssertEqual(ProviderTransport.Receiver.failure(URLError(code)), .interrupted)
        }
        XCTAssertEqual(ProviderTransport.Receiver.failure(nil), .interrupted)
    }

    func testAbsurdCountsAreCapped() throws {
        let event = #"{"choices":[],"usage":{"prompt_tokens":9200000000000000000,"completion_tokens":-5}}"#
        XCTAssertEqual(try client(.compatible).pieces(event), [.usage(TokenUsage(input: 100_000_000, output: 0))])
    }

    private func client(_ kind: Provider.Kind, address: String? = nil) throws -> ProviderClient {
        ProviderClient(provider: Provider(id: UUID(), name: "Test", kind: kind,
                                          address: try ProviderRules.address(address ?? (kind == .compatible ? "https://example.com/v1/" : nil), kind: kind),
                                          key: "secret-key-1234"))
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testEventsSurviveAnySplit() throws {
        let stream = Data("event: a\r\ndata: {\"text\":\"héllo 👋\"}\r\n\r\n: comment\ndata: one\ndata: two\n\ndata: unfinished".utf8)
        for size in 1...stream.count {
            var parser = EventParser()
            var events: [String] = []
            var rest = stream[...]
            while !rest.isEmpty {
                events += try parser.feed(Data(rest.prefix(size)))
                rest = rest.dropFirst(size)
            }
            XCTAssertEqual(events, ["{\"text\":\"héllo 👋\"}", "one\ntwo"], "chunk size \(size)")
        }
    }

    func testOversizedEventsAreRefused() throws {
        // Many short lines and no blank line to end the event.
        var parser = EventParser()
        XCTAssertThrowsError(try parser.feed(Data(String(repeating: "data: x\n", count: EventParser.lineLimit + 1).utf8)))
        parser = EventParser()
        let line = Data(("data: " + String(repeating: "x", count: 1024 * 1024) + "\n").utf8)
        XCTAssertThrowsError(try (0..<5).forEach { _ in _ = try parser.feed(line) })
        // The limits are per event, so a long reply is fine.
        parser = EventParser()
        let events = try parser.feed(Data(String(repeating: "data: x\n\n", count: EventParser.lineLimit + 1).utf8))
        XCTAssertEqual(events.count, EventParser.lineLimit + 1)
    }

    func testEachProviderGetsItsOwnRequest() throws {
        let messages = [Message(role: "user", text: "Hi"), Message(role: "assistant", text: "Hello"), Message(role: "user", text: "Bye")]
        let openAI = try client(.openAI).replyRequest(model: ProviderModel(id: "m", label: "M", maxOutput: nil), messages: messages, instructions: "Be kind.", output: 900)
        XCTAssertEqual(openAI.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(openAI.value(forHTTPHeaderField: "Authorization"), "Bearer secret-key-1234")
        XCTAssertEqual(try body(openAI)["store"] as? Bool, false)
        XCTAssertEqual(try body(openAI)["instructions"] as? String, "Be kind.")
        XCTAssertEqual((try body(openAI)["input"] as? [[String: String]])?.map { $0["content"] }, ["Hi", "Hello", "Bye"])

        let anthropic = try client(.anthropic).replyRequest(model: ProviderModel(id: "m", label: "M", maxOutput: 8000), messages: messages, instructions: "Be kind.", output: 900)
        XCTAssertEqual(anthropic.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "x-api-key"), "secret-key-1234")
        XCTAssertNil(anthropic.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try body(openAI)["max_output_tokens"] as? Int, 900)
        XCTAssertEqual(try client(.anthropic).outputLimit(of: ProviderModel(id: "m", label: "M", maxOutput: 8000)), 8000, "never more than the model allows")
        XCTAssertEqual(try body(anthropic)["system"] as? String, "Be kind.")

        let compatible = try client(.compatible).replyRequest(model: ProviderModel(id: "m", label: "M", maxOutput: nil), messages: messages, instructions: "Be kind.", output: 900)
        XCTAssertEqual(compatible.url?.absoluteString, "https://example.com/v1/chat/completions")
        XCTAssertEqual((try body(compatible)["messages"] as? [[String: String]])?.map { $0["role"] }, ["system", "user", "assistant", "user"])
        for request in [anthropic, compatible] { XCTAssertEqual(try body(request)["max_tokens"] as? Int, 900) }
        for request in [openAI, anthropic, compatible] {
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("secret-key"))
        }
    }

    /// A model that reads only about an app on a Mac says that it runs there.
    func testAModelIsToldWhereItRuns() throws {
        func told(_ address: String) throws -> String {
            let provider = Provider(id: UUID(), name: "Example AI", kind: .compatible, address: try XCTUnwrap(URL(string: address)), key: "secret-key-1234")
            let setting = ProviderClient(provider: provider).setting(of: ProviderModel(id: "family-small", label: "Small", maxOutput: nil))
            return ChatInstructions.forSend(text: "Be kind.", at: Date(timeIntervalSince1970: 0), in: try XCTUnwrap(TimeZone(identifier: "UTC")), setting: setting)
        }
        let away = try told("https://example.com/v1"), here = try told("http://127.0.0.1:1234/v1")
        for text in [away, here] {
            XCTAssertTrue(text.contains("You are the AI model family-small") && text.hasSuffix("\n\nBe kind."))
            XCTAssertFalse(text.contains("secret-key") || text.contains("This Mac's"))
        }
        XCTAssertTrue(away.contains("You don’t run on that Mac.") && away.contains("“Example AI”"))
        XCTAssertTrue(here.contains("on that same Mac") && !here.contains("You don’t run"))
        XCTAssertFalse(ChatInstructions.forSend(text: "", at: Date(), in: .current).contains("AI model"), "localGPT.app says nothing about it")
    }

    func testRepliesFromEachProvider() throws {
        let openAI = try client(.openAI)
        XCTAssertEqual(try openAI.pieces(#"{"type":"response.output_text.delta","delta":"Hi"}"#), [.text("Hi")])
        XCTAssertEqual(try openAI.pieces(#"{"type":"response.completed","response":{"usage":{"input_tokens":5,"output_tokens":2}}}"#),
                       [.usage(TokenUsage(input: 5, output: 2)), .end(note: "")])
        XCTAssertEqual(try openAI.pieces(#"{"type":"response.created","response":{}}"#), [])
        XCTAssertThrowsError(try openAI.pieces(#"{"type":"response.failed","response":{"error":{"message":"secret"}}}"#))

        let anthropic = try client(.anthropic)
        XCTAssertEqual(try anthropic.pieces(#"{"type":"message_start","message":{"usage":{"input_tokens":9,"output_tokens":1}}}"#),
                       [.usage(TokenUsage(input: 9, output: 1))])
        XCTAssertEqual(try anthropic.pieces(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hidden"}}"#), [])
        XCTAssertEqual(try anthropic.pieces(#"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hi"}}"#), [.text("Hi")])
        XCTAssertEqual(try anthropic.pieces(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}"#),
                       [.usage(TokenUsage(input: 0, output: 12)), .end(note: "")])
        XCTAssertThrowsError(try anthropic.pieces(#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#)) {
            XCTAssertEqual($0 as? ProviderFailure, .refused)
        }

        let compatible = try client(.compatible)
        XCTAssertEqual(try compatible.pieces(#"{"choices":[{"delta":{"content":"Hi"},"finish_reason":null}]}"#), [.text("Hi")])
        XCTAssertEqual(try compatible.pieces(#"{"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":4}}"#),
                       [.usage(TokenUsage(input: 3, output: 4))])
        guard case .end(let note)? = try compatible.pieces(#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#).first else {
            return XCTFail("Expected an ending")
        }
        XCTAssertFalse(note.isEmpty)
        XCTAssertEqual(try compatible.pieces("[DONE]"), [])
        XCTAssertThrowsError(try compatible.pieces("<html>"))
    }

    func testAddressesAndKeys() throws {
        for bad in ["http://example.com/v1", "ftp://example.com", "https://user:pass@example.com", "https://example.com/v1?key=1", "example.com", "",
                    "http://127.0.0.1.example.com/v1", "http://localhost@example.com/v1"] {
            XCTAssertThrowsError(try ProviderRules.address(bad, kind: .compatible), bad)
        }
        let local = try ProviderRules.address("http://localhost:11434/v1", kind: .compatible)
        XCTAssertEqual(try ProviderRules.key("", address: local), "")
        XCTAssertThrowsError(try ProviderRules.key("", address: ProviderRules.address(nil, kind: .openAI)))
        // Another computer of the home needs HTTPS too. In a private network it needs no key.
        XCTAssertEqual(try ProviderRules.key("", address: ProviderRules.address("https://studio.example.ts.net/v1", kind: .compatible)), "")
        for other in ["https://example.com/v1", "https://ts.net.example.com/v1", "https://examplets.net/v1"] {
            XCTAssertThrowsError(try ProviderRules.key("", address: ProviderRules.address(other, kind: .compatible)), other)
        }
        for (address, atHome) in [("http://192.168.1.20:11434/v1", true), ("http://10.0.0.2/v1", true), ("http://172.20.0.2/v1", true), ("http://100.100.1.1/v1", true), ("http://studio.local:1234/v1", true),
                                  ("http://studio.example.ts.net/v1", true), ("http://172.32.0.2/v1", false), ("http://192.168.1.20.example.com/v1", false), ("http://example.com/v1", false)] {
            XCTAssertThrowsError(try ProviderRules.address(address, kind: .compatible), address) {
                XCTAssertEqual($0.localizedDescription.contains("unencrypted"), atHome, address)
            }
        }
        XCTAssertThrowsError(try ProviderRules.key("two words here", address: local))
        XCTAssertFalse(ProviderRules.validModel("sk-something-pasted-by-mistake"))
    }

    func testModelsThatCannotChat() {
        for id in ["nvidia/embed-qa-4", "nvidia/nv-embedqa-e5-v5", "text-embedding-3-small", "baai/bge-m3",
                   "nvidia/llama-3.2-nv-rerankqa-1b-v1", "whisper-1", "gpt-4o-mini-tts", "omni-moderation-latest", "gpt-image-1"] {
            XCTAssertFalse(ProviderRules.canChat(id), id)
        }
        for id in ["nvidia/nemotron-3.5-lightning", "meta/llama-3.3-70b-instruct", "gpt-5", "gemini-2.5-flash", "claude-opus-5-6"] {
            XCTAssertTrue(ProviderRules.canChat(id), id)
        }
    }

    func testNvidiaChatModels() {
        XCTAssertTrue(NvidiaCatalog.chatModels.allSatisfy { ProviderRules.canChat($0) && ProviderRules.validModel($0) })
        XCTAssertFalse(NvidiaCatalog.chatModels.contains("nvidia/embed-qa-4"))
        XCTAssertTrue(NvidiaCatalog.covers(URL(string: "https://integrate.api.nvidia.com/v1")!))
        XCTAssertFalse(NvidiaCatalog.covers(URL(string: "https://integrate.api.nvidia.com.evil.example/v1")!))
    }

    func testModelList() throws {
        let models = try ProviderClient.models(Data(#"{"data":[{"id":"a","display_name":"Model A","max_tokens":64000},{"id":"b"},{"id":"b"},{"id":"bad id"}]}"#.utf8))
        XCTAssertEqual(models, [ProviderModel(id: "a", label: "Model A", maxOutput: 64000), ProviderModel(id: "b", label: "b", maxOutput: nil)])
        XCTAssertThrowsError(try ProviderClient.models(Data("<html>".utf8)))
    }

    private func failure(_ status: Int, _ body: String, wait: Int? = nil) -> ProviderFailure {
        ProviderFailure(status: status, body: Data(body.utf8), wait: wait)
    }

    func testEachProvidersErrorsAreToldApart() {
        // Gemini answers a bad key with 400, sometimes inside a list.
        let gemini = #"{"error":{"code":400,"status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}"#
        XCTAssertEqual(failure(400, gemini), .key)
        XCTAssertEqual(failure(400, "[" + gemini + "]"), .key)
        XCTAssertEqual(failure(429, #"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#), .limit(wait: nil))
        XCTAssertEqual(failure(402, #"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#), .billing)
        // OpenAI uses 429 both for too many messages and for an empty account.
        XCTAssertEqual(failure(429, #"{"error":{"type":"insufficient_quota","code":"credit_balance_exhausted"}}"#, wait: 5), .billing)
        XCTAssertEqual(failure(429, #"{"error":{"code":"rate_limit_exceeded"}}"#, wait: 5), .limit(wait: 5))
        XCTAssertEqual(failure(400, #"{"error":{"code":"context_length_exceeded"}}"#), .tooLong)
        XCTAssertEqual(failure(400, #"{"error":{"code":"model_not_found"}}"#), .model)
        // Anthropic
        XCTAssertEqual(failure(529, #"{"type":"error","error":{"type":"overloaded_error"}}"#), .unavailable)
        XCTAssertEqual(failure(404, #"{"type":"error","error":{"type":"not_found_error"}}"#), .model)
        XCTAssertEqual(failure(403, #"{"type":"error","error":{"type":"permission_error"}}"#), .denied)
        let cap = #"{"type":"error","error":{"type":"rate_limit_error","details":{"error_code":"enforced_spend_limit_reached"}}}"#
        XCTAssertEqual(failure(429, cap), .billing, "waiting doesn't help")
        XCTAssertEqual(failure(429, #"{"error":{"type":"rate_limit_error","details":{"error_code":"new"}}}"#), .limit(wait: nil))
        XCTAssertEqual(failure(400, #"{"type":"error","error":{"type":"invalid_request_error"}}"#), .rejected)
        XCTAssertEqual(failure(400, #"{"error":{"type":"invalid_request_error","code":"unsupported_parameter"}}"#), .unsupported)
        // NVIDIA
        XCTAssertEqual(failure(403, #"{"status":403,"title":"Forbidden","detail":"Authorization failed"}"#), .denied)
        XCTAssertEqual(failure(410, "gone"), .model)
        XCTAssertEqual(failure(422, #"{"detail":"bad"}"#), .rejected)
        XCTAssertEqual(failure(202, ""), .interrupted, "it may still run and be charged for")
        for odd in ["", "[]", "null", "<html>", #"{"error":"text"}"#, #"{"error":{"code":7,"details":"x"}}"#] {
            XCTAssertEqual(failure(500, odd), .unavailable, odd)
        }
    }

    func testErrorsInsideAReplyAreToldApart() throws {
        func thrown(_ kind: Provider.Kind, _ event: String) throws -> ProviderFailure? {
            let client = try client(kind)
            do { _ = try client.pieces(event) } catch { return error as? ProviderFailure }
            return nil
        }
        XCTAssertEqual(try thrown(.openAI, #"{"type":"response.failed","response":{"error":{"code":"rate_limit_exceeded","message":"m"}}}"#), .limit(wait: nil))
        XCTAssertEqual(try thrown(.openAI, #"{"type":"error","code":"insufficient_quota","message":"m"}"#), .billing)
        XCTAssertEqual(try thrown(.anthropic, #"{"type":"error","error":{"type":"rate_limit_error"}}"#), .limit(wait: nil))
        XCTAssertEqual(try thrown(.anthropic, #"{"type":"error","error":{"type":"overloaded_error"}}"#), .unavailable)
        XCTAssertEqual(try thrown(.compatible, #"{"error":{"type":"insufficient_quota"}}"#), .billing)
    }

    func testWaitsReadNaturally() {
        XCTAssertTrue(ProviderFailure.limit(wait: 20).localizedDescription.contains("20 seconds"))
        XCTAssertTrue(ProviderFailure.limit(wait: 600).localizedDescription.contains("10 minutes"))
        XCTAssertTrue(ProviderFailure.limit(wait: nil).localizedDescription.contains("a minute"))
    }

    func testAKeyPastedAsANameIsRefused() {
        for key in ["sk-proj-made-up", "nvapi-made-up", "AIzaMadeUp", "AQ.made-up"] {
            XCTAssertThrowsError(try ProviderRules.name(key))
            XCTAssertFalse(ProviderRules.validModel(key))
        }
    }
}
