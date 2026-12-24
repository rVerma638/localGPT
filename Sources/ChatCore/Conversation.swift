import Foundation

public struct Message: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let role: String
    public let text: String

    public init(role: String, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
    }
}

public enum Mode: String, Codable, Sendable {
    case demo = "Offline demo"
    case openAI = "OpenAI"
    case nvidia = "NVIDIA"
}

public enum AssistantContext: Codable, Hashable, Sendable {
    case note(UUID)
    case digest(String)
}

public struct Conversation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mode: Mode
    public let model: String
    public private(set) var usedReference: Bool?
    public let workspace: AssistantContext?

    public mutating func attachWorkspace() {
        if workspace != nil { usedReference = true }
    }
    public private(set) var messages: [Message]
    public var title: String {
        String((messages.first?.text ?? "New chat").prefix(64)).replacingOccurrences(of: "\n", with: " ")
    }

    public init(mode: Mode, model: String, usedReference: Bool = false, workspace: AssistantContext? = nil) {
        self.workspace = workspace
        self.usedReference = usedReference ? true : nil
        id = UUID()
        self.mode = mode
        self.model = model
        messages = []
    }

    // An unanswered submission is local evidence only. Never replay it as provider context.
    public var completedMessages: [Message] {
        messages.filter { $0.role == "user" || $0.role == "assistant" }
    }

    public var needsReview: Bool { messages.last?.role == "interrupted" }

    public mutating func checkpoint(_ prompt: String) {
        messages.append(Message(role: "interrupted", text: prompt))
    }

    public mutating func completeCheckpoint(reply: String) {
        guard needsReview, let prompt = messages.popLast() else { return }
        append(prompt: prompt.text, reply: reply)
    }

    public mutating func append(prompt: String, reply: String) {
        messages += [Message(role: "user", text: prompt), Message(role: "assistant", text: reply)]
    }

    public func demoReply(to prompt: String) -> String {
        Self.demoReply(to: prompt, history: completedMessages)
    }

    public static func demoReply(to prompt: String, history: [Message]) -> String {
        if let first = history.first {
            return "Your first message in this chat was “\(first.text.prefix(180))”. This is turn \(history.count / 2 + 1). No data left your Mac."
        }
        return "I received “\(prompt.prefix(160))”. This is an offline demonstration. Ask me what you said first, or start a new chat and choose NVIDIA or OpenAI for a live reply."
    }
}
