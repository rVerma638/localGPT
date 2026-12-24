import XCTest
@testable import ChatCore

final class OpenAITests: XCTestCase {
    func testRequestUsesOnlySelectedTranscriptAndNoTools() throws {
        let history = [Message(role: "user", text: "one"), Message(role: "assistant", text: "two"),
                       Message(role: "user", text: "three")]
        let request = try OpenAI.request(messages: history, model: " demo ", key: "fixture-only")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-only")
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("fixture-only"))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, "demo")
        XCTAssertEqual(payload["store"] as? Bool, false)
        XCTAssertEqual(payload["background"] as? Bool, false)
        XCTAssertEqual(payload["max_output_tokens"] as? Int, 4096)
        XCTAssertNil(payload["tools"])
        XCTAssertEqual(payload["input"] as? [[String: String]], history.map { ["role": $0.role, "content": $0.text] })
    }

    func testAppInstructionsAreSeparateFromTheTranscript() throws {
        let request = try OpenAI.request(messages: [Message(role: "user", text: "Local date?")],
                                        model: "demo", key: "fixture", instructions: "Clock fixture")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(payload["instructions"] as? String, "Clock fixture")
        XCTAssertEqual(payload["input"] as? [[String: String]], [["role": "user", "content": "Local date?"]])
    }

    func testInvalidInputFailsBeforeDispatch() {
        let user = Message(role: "user", text: "hello")
        for key in ["", "bad\r\nheader"] {
            XCTAssertThrowsError(try OpenAI.request(messages: [user], model: "demo", key: key))
        }
        for history in [[], [Message(role: "system", text: "hidden"), user],
                        [Message(role: "user", text: String(repeating: "a", count: 262144))]] {
            XCTAssertThrowsError(try OpenAI.request(messages: history, model: "demo", key: "fake"))
        }
    }

    func testOnlyAssistantTextAndRefusalsAreDisplayed() throws {
        let response = """
        {"status":"completed","output":[
          {"type":"reasoning","content":[{"type":"output_text","text":"private"}]},
          {"type":"message","role":"assistant","content":[
            {"type":"output_text","text":"first"},{"type":"output_text","text":"second"}]},
          {"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"declined"}]}
        ]}
        """
        XCTAssertEqual(try OpenAI.parse(Data(response.utf8), status: 200), "first\nsecond\ndeclined")
    }

    func testFailuresNeverEchoServerContent() {
        let errors: [Int: OpenAI.Failure] = [200: .uncertain, 307: .uncertain, 401: .key, 403: .denied,
                                              413: .tooLarge, 429: .limit, 500: .uncertain]
        for (status, failure) in errors {
            XCTAssertThrowsError(try OpenAI.parse(Data("sensitive".utf8), status: status)) {
                XCTAssertEqual($0 as? OpenAI.Failure, failure)
                XCTAssertFalse($0.localizedDescription.contains("sensitive"))
            }
        }
        for status in ["incomplete", "failed", "completed"] {
            let payload = Data("{\"status\":\"\(status)\",\"output\":[]}".utf8)
            XCTAssertThrowsError(try OpenAI.parse(payload, status: 200)) {
                XCTAssertEqual($0 as? OpenAI.Failure, status == "incomplete" ? .incomplete : .uncertain)
            }
        }
    }
}
