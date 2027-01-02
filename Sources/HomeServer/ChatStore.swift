import ChatCore
import Foundation

/// A passage that was sent with a question about files. A later correction shows in the fingerprint.
struct Citation: Codable, Equatable {
    let reference: Reference
    let fingerprint: String
}

struct ChatSummary: Codable, Equatable {
    let id: UUID
    let title: String
    let providerID: UUID
    let providerName: String
    let model: String
    let updated: Date
    /// The files and facts this chat asks about. A later question can change them.
    var files: [UUID] = []
    var pinned = false
    /// Out of the main list, and read-only until it is restored.
    var archived = false
    /// The person's own name for a group of chats. Empty when it is in none.
    var folder = ""
    /// Home wrote its replies from a script. No provider or model took part.
    var demo = false
    /// Its files are this project's. Nil for every other chat.
    var project: UUID?
}

struct ChatMessage: Codable, Equatable {
    enum State: String, Codable {
        case done, pending, stopped, failed
        /// Home spoke instead of the AI, which never got the question. Later questions don't carry it either.
        case held
    }

    let id: Int
    let role: String
    let text: String
    let state: State
    /// Why a reply is incomplete, in words for the reader.
    let note: String
    /// What a reply about files could cite. Nil in every other chat.
    var citations: [Citation]?
    /// What the provider counted. Nil when it gave no counts.
    var usage: TokenUsage?
    /// What Home searched the web for before the reply. Nil when it didn't.
    var web: WebFindings?
    /// The photos that went with a question. Nil in every other message.
    var photos: [UUID]?
}

/// One person's chats, in a file no other account opens.
final class ChatStore: Sendable {
    private static let version = 8
    static let missing = HomeError.missing("This chat has been deleted.")
    static let isArchived = HomeError.busy("This chat is archived. Restore it to continue.")

    let db: CipherDatabase
    /// The project of each chat that has one, and the chats of projects this person was removed from. Hidden chats are
    /// kept, and nothing here reads or changes them.
    private let projects: [UUID: UUID]
    private let hidden: Set<UUID>
    private let starting: (project: UUID, link: @Sendable (UUID) throws -> Void)?

    /// The same chats as one person may see them now.
    init(_ store: ChatStore, projects: [UUID: UUID], hidden: Set<UUID>, starting: (project: UUID, link: @Sendable (UUID) throws -> Void)?) {
        (db, self.projects, self.hidden, self.starting) = (store.db, projects, hidden, starting)
    }

    init(_ db: CipherDatabase) throws {
        (self.db, projects, hidden, starting) = (db, [:], [], nil)
        try db.locked {
            let current = try db.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
            guard current <= Self.version else { throw LibraryError.newer }
            if current == 0 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE chat(
                        id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, provider_id TEXT NOT NULL,
                        provider_name TEXT NOT NULL, model TEXT NOT NULL, updated INTEGER NOT NULL
                    );
                    CREATE TABLE message(
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        chat_id TEXT NOT NULL REFERENCES chat(id) ON DELETE CASCADE,
                        role TEXT NOT NULL CHECK(role IN ('user', 'assistant')),
                        text TEXT NOT NULL, state TEXT NOT NULL, note TEXT NOT NULL,
                        input_tokens INTEGER NOT NULL, output_tokens INTEGER NOT NULL, created INTEGER NOT NULL
                    );
                    CREATE INDEX message_chat ON message(chat_id, id);
                    PRAGMA user_version = 1;
                    """)
                }
            }
            if current < 2 {
                try db.transaction {
                    try db.execute("ALTER TABLE chat ADD COLUMN files TEXT NOT NULL DEFAULT '[]'")
                    try db.execute("ALTER TABLE message ADD COLUMN citations TEXT NOT NULL DEFAULT ''")
                    try db.execute("PRAGMA user_version = 2")
                }
            }
            if current < 3 {
                try db.transaction {
                    try db.execute("ALTER TABLE chat ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0")
                    try db.execute("ALTER TABLE chat ADD COLUMN archived INTEGER NOT NULL DEFAULT 0")
                    try db.execute("PRAGMA user_version = 3")
                }
            }
            if current < 4 {
                try db.transaction {
                    try db.execute("ALTER TABLE chat ADD COLUMN folder TEXT NOT NULL DEFAULT ''")
                    try db.execute("PRAGMA user_version = 4")
                }
            }
            if current < 5 {
                try db.transaction {
                    try db.execute("CREATE TABLE template(id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, text TEXT NOT NULL)")
                    try db.execute("PRAGMA user_version = 5")
                }
            }
            if current < 6 {
                try db.transaction {
                    // "since" holds when this began, in seconds. "digest" and "question" hold results that were opened.
                    try db.execute("CREATE TABLE opened(kind TEXT NOT NULL, value INTEGER NOT NULL, PRIMARY KEY(kind, value))")
                    try db.execute("INSERT INTO opened VALUES ('since', ?)", [.int(Int(Date().timeIntervalSince1970))])
                    try db.execute("PRAGMA user_version = 6")
                }
            }
            if current < 7 {
                try db.transaction {
                    try db.execute("""
                    CREATE TABLE photo(
                        id TEXT PRIMARY KEY NOT NULL, message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
                        place INTEGER NOT NULL, bytes BLOB NOT NULL
                    )
                    """)
                    try db.execute("CREATE INDEX photo_message ON photo(message_id, place)")
                    try db.execute("PRAGMA user_version = 7")
                }
            }
            if current < 8 {
                try db.transaction {
                    try db.execute("ALTER TABLE message ADD COLUMN web TEXT NOT NULL DEFAULT ''")
                    try db.execute("PRAGMA user_version = 8")
                }
            }
            // A reply that was still arriving when the server stopped cannot finish. It is never sent again.
            try db.execute("""
            UPDATE message SET state = 'failed',
                note = CASE WHEN chat_id IN (SELECT id FROM chat WHERE provider_id = ?) THEN ? ELSE ? END WHERE state = 'pending'
            """, [.text(Demo.id.uuidString), .text(Demo.interrupted),
                           .text("The server stopped before this reply finished. The provider may still charge for it.")])
        }
    }

    private static let columns = "id, title, provider_id, provider_name, model, updated, files, pinned, archived, folder"

    private static func summary(_ row: CipherDatabase.Row) throws -> ChatSummary {
        ChatSummary(id: try row.uuid(0), title: row.text(1), providerID: try row.uuid(2), providerName: row.text(3),
                    model: row.text(4), updated: Date(timeIntervalSince1970: TimeInterval(row.int(5))),
                    files: try JSONDecoder().decode([UUID].self, from: row.data(6)),
                    pinned: row.int(7) == 1, archived: row.int(8) == 1, folder: row.text(9), demo: try row.uuid(2) == Demo.id)
    }

    func chats() throws -> [ChatSummary] { try db.locked { try allChats() } }

    /// Call it inside `locked`.
    func allChats() throws -> [ChatSummary] {
        try db.rows("SELECT \(Self.columns) FROM chat ORDER BY updated DESC, rowid DESC", read: Self.summary).filter { !hidden.contains($0.id) }.map(placed)
    }

    private func placed(_ chat: ChatSummary) -> ChatSummary {
        var chat = chat
        chat.project = projects[chat.id]
        return chat
    }

    private func checkVisible(_ chat: UUID) throws {
        guard !hidden.contains(chat) else { throw Self.missing }
    }

    func chat(_ id: UUID) throws -> ChatSummary { try db.locked { try summary(of: id) } }

    /// Call it inside `locked`.
    func summary(of id: UUID) throws -> ChatSummary {
        try checkVisible(id)
        guard let found = try db.rows("SELECT \(Self.columns) FROM chat WHERE id = ?", [.text(id.uuidString)],
                                      read: Self.summary).first else { throw Self.missing }
        return placed(found)
    }

    func messages(in chat: UUID) throws -> [ChatMessage] {
        try checkVisible(chat)
        return try db.locked {
            let photos = try photoIDs(in: chat)
            return try db.rows("SELECT id, role, text, state, note, citations, input_tokens, output_tokens, web FROM message WHERE chat_id = ? ORDER BY id",
                        [.text(chat.uuidString)]) {
                guard let state = ChatMessage.State(rawValue: $0.text(3)) else { throw HomeError.storage }
                let citations = $0.data(5), web = $0.data(8)
                return ChatMessage(id: $0.int(0), role: $0.text(1), text: $0.text(2), state: state, note: $0.text(4),
                                   citations: citations.isEmpty ? nil : try JSONDecoder().decode([Citation].self, from: citations),
                                   usage: TokenUsage(input: $0.int(6), output: $0.int(7)).reported, web: web.isEmpty ? nil : try JSONDecoder().decode(WebFindings.self, from: web), photos: photos[$0.int(0)])
            }
        }
    }

    static func answered(_ messages: [ChatMessage]) -> [(question: ChatMessage, answer: ChatMessage)] {
        zip(messages, messages.dropFirst()).filter { $0.role == "user" && $1.role == "assistant" && $1.state == .done }.map { ($0, $1) }
    }

    /// Finished questions and answers. Anything unfinished stays on this Mac and out of later requests.
    static func history(_ messages: [ChatMessage]) -> [Message] {
        answered(messages).flatMap { question, answer -> [Message] in
            // Only what the reply cites matters for the next question.
            let cited = Set(Citations.numbers(in: answer.text))
            let references = answer.citations?.map(\.reference).filter { cited.contains($0.number) }
            return [Message(role: "user", text: question.text),
                    Message(role: "assistant", text: answer.web == nil ? answer.text : Self.withoutPages(answer.text), references: references)]
        }
    }

    /// The next search numbers its pages anew, so an earlier reply's markers would point at the wrong ones.
    private static func withoutPages(_ text: String) -> String { text.replacing(#/ ?\[\s*W\d{1,3}(?:\s*[,;]\s*W\d{1,3})*\s*\]/#, with: "") }

    func create(provider: UUID, named name: String, model: String, prompt: String, files: [UUID] = []) throws -> ChatSummary {
        let title = String(prompt.prefix(64)).replacingOccurrences(of: "\n", with: " ")
        let chat = ChatSummary(id: UUID(), title: title, providerID: provider, providerName: name,
                               model: model, updated: Date(), files: files, demo: provider == Demo.id, project: starting?.project)
        // First, so a chat of a project never exists without its rule. It fails for someone who was just removed.
        try starting?.link(chat.id)
        try db.locked {
            try db.execute("INSERT INTO chat(\(Self.columns)) VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, '')",
                           [.text(chat.id.uuidString), .text(title), .text(provider.uuidString), .text(name),
                            .text(model), .int(Int(chat.updated.timeIntervalSince1970)),
                            .text(try Self.text(files))])
        }
        return chat
    }

    private static func text(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    /// Saves the question and an empty reply before anything is sent, with its photos and the chat's new files if they changed. Returns the
    /// reply's ID.
    func begin(_ prompt: String, in chat: UUID, citations: [Citation]? = nil, files: [UUID]? = nil, photos: [Data] = []) throws -> Int {
        try checkVisible(chat)
        let now = Int(Date().timeIntervalSince1970)
        return try db.locked {
            try db.transaction {
                let insert = "INSERT INTO message(chat_id, role, text, state, note, input_tokens, output_tokens, created, citations) VALUES (?, ?, ?, ?, '', 0, 0, ?, ?)"
                try db.execute("UPDATE chat SET updated = ? WHERE id = ? AND archived = 0", [.int(now), .text(chat.uuidString)])
                if db.changes == 0, try !db.rows("SELECT 1 FROM chat WHERE id = ?", [.text(chat.uuidString)], read: { _ in true }).isEmpty {
                    throw Self.isArchived
                }
                guard db.changes == 1 else { throw Self.missing }
                if let files { try db.execute("UPDATE chat SET files = ? WHERE id = ?", [.text(try Self.text(files)), .text(chat.uuidString)]) }
                try db.execute(insert, [.text(chat.uuidString), .text("user"), .text(prompt), .text("done"), .int(now), .text("")])
                if !photos.isEmpty { try add(photos, to: try db.rows("SELECT last_insert_rowid()") { $0.int(0) }[0]) }
                try db.execute(insert, [.text(chat.uuidString), .text("assistant"), .text(""), .text("pending"), .int(now),
                                        .text(try citations.map(Self.text) ?? "")])
                return try db.rows("SELECT last_insert_rowid()") { $0.int(0) }[0]
            }
        }
    }

    func finish(_ reply: Int, text: String, state: ChatMessage.State, note: String, usage: TokenUsage, web: WebFindings? = nil) throws {
        try db.locked {
            try db.execute("""
            UPDATE message SET text = ?, state = ?, note = ?, input_tokens = ?, output_tokens = ?, web = ?
            WHERE id = ? AND state = 'pending'
            """, [.text(text), .text(state.rawValue), .text(note), .int(usage.input), .int(usage.output), .text(try web.map(Self.text) ?? ""), .int(reply)])
        }
    }

    func usage(of reply: Int) throws -> TokenUsage? {
        try db.locked {
            try db.rows("SELECT input_tokens, output_tokens FROM message WHERE id = ?", [.int(reply)]) {
                TokenUsage(input: $0.int(0), output: $0.int(1))
            }.first
        }
    }

    func delete(_ chat: UUID) throws {
        try checkVisible(chat)
        try db.locked {
            try db.execute("DELETE FROM chat WHERE id = ?", [.text(chat.uuidString)])
            guard db.changes == 1 else { throw Self.missing }
        }
    }
}
