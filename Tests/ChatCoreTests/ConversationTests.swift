import XCTest
@testable import ChatCore

final class ConversationTests: XCTestCase {
    func testRestartPreservesContextAndRouting() throws {
        var chat = Conversation(mode: .demo, model: "")
        chat.append(prompt: "First note", reply: chat.demoReply(to: "First note"))
        let restored = try JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(chat))
        XCTAssertEqual(chat, restored)
        XCTAssertTrue(restored.demoReply(to: "Recall").contains("First note"))
        XCTAssertFalse(Conversation(mode: .demo, model: "").demoReply(to: "Recall").contains("First note"))
    }
}
