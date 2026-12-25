import ChatCore
import Foundation
import Hummingbird

/// Where a search found its words.
struct ChatMatch: Encodable, Equatable {
    let chat: UUID
    let title: String
    let archived: Bool
    /// Nil when only the title matches.
    var message: Int?
    var excerpt = ""
}

extension ChatStore {
    static func title(_ text: String) throws -> String {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(title.count), !title.contains(where: \.isNewline) else {
            throw HomeError.invalid("Enter a name of up to 100 characters.")
        }
        return title
    }

    /// Changes only what is given. The chat keeps its place in the list, because nothing was said in it.
    func change(_ chat: UUID, title: String?, pinned: Bool?, archived: Bool?) throws -> ChatSummary {
        let title = try title.map(Self.title)
        return try db.locked {
            try db.transaction {
                let id = CipherDatabase.Value.text(chat.uuidString)
                if let title { try db.execute("UPDATE chat SET title = ? WHERE id = ?", [.text(title), id]) }
                if let pinned { try db.execute("UPDATE chat SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), id]) }
                if let archived { try db.execute("UPDATE chat SET archived = ? WHERE id = ?", [.int(archived ? 1 : 0), id]) }
                return try summary(of: chat)
            }
        }
    }

    /// Chats whose title, or one message, contains every word. The newest come first.
    /// It reads this person's file only, and keeps no index of it.
    func search(_ text: String, limit: Int = 50) throws -> [ChatMatch] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return try db.locked {
            // The latest message that matches stands for its chat.
            var found: [UUID: (message: Int, excerpt: String)] = [:]
            _ = try db.rows("SELECT chat_id, id, text FROM message ORDER BY id DESC") { row in
                let chat = try row.uuid(0)
                guard found[chat] == nil else { return }
                let body = row.text(2)
                if let excerpt = Self.excerpt(of: body, around: words) { found[chat] = (row.int(1), excerpt) }
            }
            return try Array(allChats().compactMap { chat in
                if let match = found[chat.id] {
                    return ChatMatch(chat: chat.id, title: chat.title, archived: chat.archived, message: match.message, excerpt: match.excerpt)
                }
                return Self.excerpt(of: chat.title, around: words) == nil ? nil
                    : ChatMatch(chat: chat.id, title: chat.title, archived: chat.archived)
            }.prefix(limit))
        }
    }

    /// The words around the first match, or nil unless every word is there. Case and accents don't matter.
    static func excerpt(of text: String, around words: [String]) -> String? {
        var first: Range<String.Index>?
        for word in words {
            guard let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            if first == nil { first = range }
        }
        guard let first else { return nil }
        let start = text.index(first.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(first.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
        let middle = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + middle + (end < text.endIndex ? "…" : "")
    }
}

extension HomeServer {
    func addChatActions(to router: Router<BasicRequestContext>) {
        struct Change: Decodable {
            let title: String?
            let pinned: Bool?
            let archived: Bool?
        }
        router.patch("/api/chats/:id") { request, context in
            _ = try self.account(request)
            let form = try await Self.body(Change.self, request)
            // Access is checked again, because a slow request could outlast it.
            let chats = try self.store.chats(of: try self.account(request))
            return try Self.json(try chats.change(try Self.id(context), title: form.title, pinned: form.pinned, archived: form.archived))
        }

        struct Search: Decodable {
            let text: String
        }
        // The words are sent in the body, so they never appear in an address.
        router.post("/api/chats/search") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(Search.self, request)
            guard form.text.count <= 500 else { throw HomeError.invalid("Search for fewer words.") }
            return try Self.json(try self.store.chats(of: try self.account(request)).search(form.text))
        }
    }
}
