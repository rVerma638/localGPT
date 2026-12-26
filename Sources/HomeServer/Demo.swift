import ChatCore
import Foundation

/// Scripted replies that Home writes itself, so someone can try a chat without a key or a connection.
/// It isn't a provider: there is no address or key, and nothing here can make a request.
enum Demo {
    /// Marks a demo chat in the person's file. It must never change, or those chats couldn't be continued.
    static let id = UUID(uuidString: "00000000-0000-4000-8000-00000000DE30")!
    static let name = "Offline demo"
    static let model = "scripted-replies"
    static let about = "Try how a chat works. Home writes the replies from a script, and no AI model answers. Your messages stay on the home Mac."
    /// Shown under every reply, so one read on its own can't pass for an answer.
    static let note = "Demo reply, not an AI answer. Nothing was sent to a provider."
    static let stopped = "Stopped. This was a demo reply, and nothing was sent to a provider."
    static let interrupted = "The server stopped before this demo reply finished. Nothing was sent to a provider."

    static func reply(to prompt: String, history: [Message]) -> String {
        let quoted = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160)
        let start = "This is a demo reply. Home wrote it from a script, and no AI model read your message."
        guard let first = history.first(where: { $0.role == "user" }) else {
            return start + "\n\nYou wrote: “\(quoted)”\n\nYou can stop a reply while it arrives, reload the page or close it. The chat is kept. Send another message to see that it remembers this one."
        }
        let earlier = first.text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160)
        return start + "\n\nThis is message \(history.count / 2 + 1) of this chat. You began with: “\(earlier)”\n\nNow you wrote: “\(quoted)”\n\nFor real answers, start a new chat and choose a model."
    }

    /// The reply in the pieces it arrives in, a word at a time.
    static func pieces(of reply: String) -> [String] {
        var pieces: [String] = []
        for character in reply {
            if pieces.isEmpty || pieces[pieces.count - 1].last == " " { pieces.append("") }
            pieces[pieces.count - 1].append(character)
        }
        return pieces
    }
}
