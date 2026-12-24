import Foundation

public struct Message: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let role: String
    public let text: String
    /// Passages behind a question or answer about files. Nil for every other message.
    public let references: [Reference]?

    public init(role: String, text: String, references: [Reference]? = nil) {
        self.id = UUID()
        self.role = role
        self.text = text
        self.references = references
    }

    /// Markers in the reply that match no passage sent with the question.
    public var unmatchedCitations: [Int] {
        guard let references else { return [] }
        return Citations.numbers(in: text).filter { number in !references.contains { $0.number == number } }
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
    case library(Set<UUID>)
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

    public mutating func checkpoint(_ prompt: String, references: [Reference]? = nil) {
        messages.append(Message(role: "interrupted", text: prompt, references: references))
    }

    public mutating func completeCheckpoint(reply: String) {
        guard needsReview, let prompt = messages.popLast() else { return }
        // Keep only the passages the reply cites, so the chat never lists unused sources.
        let cited = Set(Citations.numbers(in: reply))
        messages += [Message(role: "user", text: prompt.text),
                     Message(role: "assistant", text: reply,
                             references: prompt.references?.filter { cited.contains($0.number) })]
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
