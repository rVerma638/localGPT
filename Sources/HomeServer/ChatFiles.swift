import ChatCore
import Foundation
import Hummingbird

/// Files that someone added to a chat instead of to their own files. They are in a library of their own, which only chats
/// use: no list, search, digest or scheduled question sees it. A file stays as long as a chat lists or cites it.
extension HomeStore {
    static func chatFilesFile(_ person: UUID) -> String { "chat-files-\(person.uuidString.lowercased()).v1.db" }

    /// How long a file waits for its first question.
    static let unsentLifetime: TimeInterval = 24 * 60 * 60

    /// Nil until this person adds one.
    func chatFiles(of person: UUID) throws -> Library? {
        try opening {
            let name = Self.chatFilesFile(person)
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { return nil }
            return try openLibrary(named: name)
        }
    }

    /// Saves a file for a chat. The same file again is another one, because the two can be in questions that aren't sent yet,
    /// and taking one out must leave the other.
    func addChatFile(_ content: FileImport.Content, for person: Account, now: Date = Date()) throws -> LibraryEntry {
        let library = try opening { try openLibrary(named: Self.chatFilesFile(person.id)) }
        let id: UUID
        if case .note(let note) = content { id = note.id } else { id = UUID() }
        // First, so a clean-up in another tab never sees the file without it.
        try library.db.locked {
            try library.db.execute(Self.waiting)
            try library.db.execute("INSERT INTO waiting VALUES (?, ?)", [.text(id.uuidString), .int(Int(now.timeIntervalSince1970))])
        }
        switch content {
        case .note(let note): try library.add(note)
        case .document(let document): try library.add(document, as: id)
        }
        guard let entry = try library.entries().first(where: { $0.id == id }) else { throw HomeError.storage }
        return entry
    }

    private static let waiting = "CREATE TABLE IF NOT EXISTS waiting(id TEXT PRIMARY KEY NOT NULL, since INTEGER NOT NULL)"

    /// Removes what no chat uses: the ones in `ids`, and any that waited too long for a question. Run it where questions are
    /// accepted (`ReplyCenter.alone`), so that none can begin to use a file between the look and the removal.
    func clearChatFiles(of person: Account, _ ids: Set<UUID> = [], now: Date = Date()) throws {
        guard let library = try chatFiles(of: person.id) else { return }
        let limit = CipherDatabase.Value.int(Int((now - Self.unsentLifetime).timeIntervalSince1970))
        // The files before what is recent, so one that is added meanwhile isn't in the list.
        let entries = try library.entries()
        let recent = try library.db.locked {
            try library.db.execute(Self.waiting)
            return Set(try library.db.rows("SELECT id FROM waiting WHERE since > ?", [limit]) { try $0.uuid(0) })
        }
        // One database after the other, because a backup is the only one that may hold two.
        let used = try chats(of: person).usedFiles()
        for entry in entries where !used.contains(entry.id) && (ids.contains(entry.id) || !recent.contains(entry.id)) {
            do { try library.delete(entry.id) } catch LibraryError.missing {}
        }
        try library.db.locked { try library.db.execute("DELETE FROM waiting WHERE since <= ?", [limit]) }
    }
}

extension ChatStore {
    /// The files that chats list, and the sources of their answers. Without a chat it covers all of this person's, also
    /// those of a project they are out of now, because these come back if they do.
    func usedFiles(in chat: UUID? = nil) throws -> Set<UUID> {
        let chosen = chat.map { [CipherDatabase.Value.text($0.uuidString)] } ?? []
        return try db.locked {
            let listed = try db.rows("SELECT f.value FROM chat, json_each(chat.files) f" + (chat == nil ? "" : " WHERE chat.id = ?"), chosen) { try $0.uuid(0) }
            let cited = try db.rows("""
            SELECT DISTINCT json_extract(c.value, '$.reference.sourceID')
            FROM message, json_each(CASE message.citations WHEN '' THEN '[]' ELSE message.citations END) c
            """ + (chat == nil ? "" : " WHERE message.chat_id = ?"), chosen) { try $0.uuid(0) }
            return Set(listed + cited)
        }
    }
}

extension HomeServer {
    /// The ones among these that this person added to a chat.
    func chatFiles(_ ids: [UUID], for account: Account) throws -> [FileView] {
        guard !ids.isEmpty, let library = try store.chatFiles(of: account.id) else { return [] }
        return try library.entries().filter { ids.contains($0.id) }.map { FileView(entry: $0, shared: false, onlyInChats: true) }
    }

    /// The conversation so far goes along with every question. So if a file that it rests on was taken away from this person,
    /// the chat can be read but not continued, also when the next question would leave that file out.
    func checkSources(of chat: ChatSummary, in chats: ChatStore, for account: Account) throws {
        let used = Array(try chats.usedFiles(in: chat.id))
        let there = try files(used, for: account, project: chat.project) + chatFiles(used, for: account)
        guard Set(there.map(\.entry.id)).isSuperset(of: used) else { throw Self.lost }
    }

    func addChatFiles(to router: Router<BasicRequestContext>) {
        // The body is the file itself, as for a person's own files. It goes to no provider before a question is sent.
        router.post("/api/chat-files") { request, _ in
            let person = try self.reader(request)
            await self.replies.alone { try? self.store.clearChatFiles(of: person) }
            return try await self.receiving(request, from: person) { content, bytes, _ in
                // Someone's access can change while a large file arrives.
                let person = try self.reader(request)
                if let library = try self.store.chatFiles(of: person.id) { try Self.checkRoom(in: library, for: bytes) }
                return try Self.json(FileView(entry: try self.store.addChatFile(content, for: person), shared: false, onlyInChats: true))
            }
        }
        // For a file that was added and then taken out again. One that a chat uses stays.
        router.delete("/api/chat-files/:id") { request, context in
            let person = try self.reader(request), id = try Self.id(context)
            guard try !self.chatFiles([id], for: person).isEmpty else { throw Self.removed }
            try await self.replies.alone { try self.store.clearChatFiles(of: person, [id]) }
            return Response(status: .noContent)
        }
    }
}
