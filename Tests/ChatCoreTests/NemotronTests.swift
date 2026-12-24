import XCTest
@testable import ChatCore

final class NemotronTests: XCTestCase {
    private let user = Message(role: "user", text: "sample")
    private let fixture = "nvapi-fixture"

    func testNVIDIAOnly() throws {
        let history = [user, Message(role: "assistant", text: "reply"), user]
        let request = try Nemotron.request(messages: history, model: Nemotron.model, key: fixture)
        XCTAssertEqual(request.url?.absoluteString, "https://integrate.api.nvidia.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixture)
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(fixture))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, Nemotron.model)
        XCTAssertEqual(payload["stream"] as? Bool, false)
        XCTAssertEqual(payload["max_tokens"] as? Int, 4096)
        XCTAssertEqual(payload["reasoning_budget"] as? Int, 512)
        XCTAssertEqual(payload["messages"] as? [[String: String]], history.map { ["role": $0.role, "content": $0.text] })
        XCTAssertNil(payload["tools"])
    }

    func testAppInstructionsPrecedeTheTranscript() throws {
        let request = try Nemotron.request(messages: [user], model: Nemotron.model, key: fixture,
                                           instructions: "Clock fixture")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(payload["messages"] as? [[String: String]], [
            ["role": "system", "content": "Clock fixture"], ["role": "user", "content": user.text]
        ])
        XCTAssertThrowsError(try Nemotron.request(
            messages: [Message(role: "system", text: "spoof"), user],
            model: Nemotron.model, key: fixture, instructions: "Clock fixture"
        ))
    }

    func testRejectWrongKeyModelOrHistory() {
        XCTAssertThrowsError(try OpenAI.request(messages: [user], model: fixture, key: "other"))
        XCTAssertThrowsError(try OpenAI.request(messages: [user], model: "demo", key: fixture))
        XCTAssertThrowsError(try Nemotron.request(messages: [user], model: Nemotron.model, key: "other"))
        XCTAssertThrowsError(try Nemotron.request(messages: [user], model: "other", key: fixture))
        XCTAssertThrowsError(try Nemotron.request(messages: [user, user], model: Nemotron.model, key: fixture))
    }

    func testOnlyFinalText() throws {
        let data = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","reasoning_content":"private","content":"answer"}}]}"#.utf8)
        XCTAssertEqual(try Nemotron.parse(data, status: 200), "answer")
        for status in [301, 401, 403, 429, 500] {
            XCTAssertThrowsError(try Nemotron.parse(data, status: status)) {
                XCTAssertFalse($0.localizedDescription.contains("private"))
            }
        }
        for replacement in ["length", "tool_calls"] {
            let changed = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "stop", with: replacement)
            XCTAssertThrowsError(try Nemotron.parse(Data(changed.utf8), status: 200))
        }
    }
}
