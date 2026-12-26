import ChatCore
import Foundation
import Hummingbird

/// Narrows a search. The times are in seconds since 1970, and `before` itself is left out.
struct ChatFilter: Decodable, Equatable {
    var provider: UUID?
    var model: String?
    var after: Int?
    var before: Int?
    /// Only chats of this project, for someone who is in it.
    var project: UUID?
}

/// Where a search found its words.
struct ChatMatch: Encodable, Equatable {
    let chat: UUID
    let title: String
    let archived: Bool
    /// Nil when only the title matches.
    var message: Int?
    var excerpt = ""
    /// The project the chat is in, if there is one.
    var project: UUID?
}

extension ChatStore {
    static func title(_ text: String) throws -> String {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(title.count), !title.contains(where: \.isNewline) else {
            throw HomeError.invalid("Enter a name of up to 100 characters.")
        }
        return title
    }

    static func folder(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 60, !name.contains(where: \.isNewline) else {
            throw HomeError.invalid("Enter a folder name of up to 60 characters.")
        }
        return name
    }

    /// A name that differs only in case is the same folder, so it takes the spelling already there. Call it inside `locked`.
    private func spelling(of folder: String) throws -> String {
        guard !folder.isEmpty else { return folder }
        return try allChats().map(\.folder)
            .first { $0.compare(folder, options: .caseInsensitive) == .orderedSame } ?? folder
    }

    /// Changes only what is given. The chat keeps its place in the list, because nothing was said in it.
    /// An empty folder takes the chat out of the one it is in.
    func change(_ chat: UUID, title: String?, pinned: Bool?, archived: Bool?, folder: String? = nil) throws -> ChatSummary {
        let title = try title.map(Self.title), folder = try folder.map(Self.folder)
        return try db.locked {
            try db.transaction {
                let id = CipherDatabase.Value.text(chat.uuidString)
                if let title { try db.execute("UPDATE chat SET title = ? WHERE id = ?", [.text(title), id]) }
                if let pinned { try db.execute("UPDATE chat SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), id]) }
                if let archived { try db.execute("UPDATE chat SET archived = ? WHERE id = ?", [.int(archived ? 1 : 0), id]) }
                if let folder { try db.execute("UPDATE chat SET folder = ? WHERE id = ?", [.text(try spelling(of: folder)), id]) }
                return try summary(of: chat)
            }
        }
    }

    /// Gives a folder another name, or joins it with the folder that has that name. Without a name the folder goes and
    /// its chats stay.
    func renameFolder(_ old: String, to new: String) throws -> [ChatSummary] {
        let new = try Self.folder(new)
        return try db.locked {
            try db.transaction {
                // Only chats this person can see. One from a project they were removed from stays as it was.
                let chats = try allChats().filter { !old.isEmpty && $0.folder == old }
                guard !chats.isEmpty else { throw HomeError.missing("This folder has no chats any more.") }
                // Another spelling of the same name is a change of its own.
                let same = new.compare(old, options: .caseInsensitive) == .orderedSame, name = same ? new : try spelling(of: new)
                for chat in chats { try db.execute("UPDATE chat SET folder = ? WHERE id = ?", [.text(name), .text(chat.id.uuidString)]) }
                return try allChats()
            }
        }
    }

    /// Chats whose title, or one message, contains every word. The newest come first.
    /// Without words, the filters choose alone. With dates, only messages written then count, and a chat needs one.
    /// It reads this person's file only, and keeps no index of it.
    func search(_ text: String, in filter: ChatFilter = ChatFilter(), limit: Int = 50) throws -> [ChatMatch] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty || filter != ChatFilter() else { return [] }
        return try db.locked {
            // The latest message that matches stands for its chat.
            var found: [UUID: (message: Int, excerpt: String)] = [:], current: Set<UUID> = []
            _ = try db.rows("SELECT chat_id, id, text FROM message WHERE created >= ? AND created < ? ORDER BY id DESC",
                            [.int(filter.after ?? 0), .int(filter.before ?? .max)]) { row in
                let chat = try row.uuid(0)
                current.insert(chat)
                guard !words.isEmpty, found[chat] == nil else { return }
                let body = row.text(2)
                if let excerpt = Self.excerpt(of: body, around: words) { found[chat] = (row.int(1), excerpt) }
            }
            return try Array(allChats().compactMap { chat in
                guard current.contains(chat.id), filter.provider == nil || filter.provider == chat.providerID,
                      filter.model == nil || filter.model == chat.model, filter.project == nil || filter.project == chat.project else { return nil }
                var match = ChatMatch(chat: chat.id, title: chat.title, archived: chat.archived, project: chat.project)
                if words.isEmpty { return match }
                if let place = found[chat.id] {
                    match.message = place.message
                    match.excerpt = place.excerpt
                    return match
                }
                return Self.excerpt(of: chat.title, around: words) == nil ? nil : match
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
            let folder: String?
        }
        router.patch("/api/chats/:id") { request, context in
            _ = try self.account(request)
            let form = try await Self.body(Change.self, request)
            // Access is checked again, because a slow request could outlast it.
            let chats = try self.store.chats(of: try self.account(request))
            return try Self.json(try chats.change(try Self.id(context), title: form.title, pinned: form.pinned, archived: form.archived, folder: form.folder))
        }

        struct Folder: Decodable {
            let from: String
            let to: String
        }
        // The names are sent in the body, so they never appear in an address.
        router.put("/api/folders") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(Folder.self, request)
            return try Self.json(try self.store.chats(of: try self.account(request)).renameFolder(form.from, to: form.to))
        }

        struct Search: Decodable {
            let text: String
            let filter: ChatFilter?
        }
        // The words are sent in the body, so they never appear in an address.
        router.post("/api/chats/search") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(Search.self, request)
            guard form.text.count <= 500 else { throw HomeError.invalid("Search for fewer words.") }
            let person = try self.account(request)
            if let project = form.filter?.project { try self.store.checkMember(person.id, of: project) }
            return try Self.json(try self.store.chats(of: person).search(form.text, in: form.filter ?? ChatFilter()))
        }
    }
}
