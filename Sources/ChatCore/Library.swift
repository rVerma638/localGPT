import Foundation
import SQLCipher

public enum LibraryError: LocalizedError, Equatable {
    case cipher, unreadable, newer, busy, full, missing, duplicate(String), database(Int32)

    public var errorDescription: String? {
        switch self {
        case .cipher: return "Encrypted storage is unavailable in this build. Nothing was saved."
        case .unreadable: return "The knowledge library could not be opened with the saved key. The file has not been changed."
        case .newer: return "The knowledge library was saved by a newer version of localGPT. Open that version."
        case .busy: return "The knowledge library is in use. Close other copies of localGPT and try again."
        case .full: return "There is not enough disk space to save this file."
        case .missing: return "This source is no longer in the library."
        case .duplicate(let title): return "This file is already in the library as “\(title)”."
        case .database(let code): return "The knowledge library reported an error (\(code)). Nothing was changed."
        }
    }
}

/// An imported file that is searched by passage. Its text stays in the library until needed.
public struct LibraryDocument: Identifiable, Equatable, Sendable {
    public enum Format: String, Sendable {
        case text, pdf
    }

    public let id: UUID
    public let title: String
    public let format: Format
    public let fingerprint: String
    /// Pages in the original PDF, or lines in a text file.
    public let length: Int
    /// PDF pages that held no readable text, such as scans.
    public let unreadPages: Int
}

/// Extracted content that is ready to save. Building it needs no access to the library.
public struct ImportedDocument: Sendable {
    public let title: String
    public let format: LibraryDocument.Format
    public let fingerprint: String
    public let original: Data
    public let length: Int
    public let unreadPages: Int
    let passages: [PassageDraft]
}

public struct Passage: Identifiable, Equatable, Sendable {
    public let sourceID: UUID
    public let ordinal: Int
    public let title: String
    public let heading: String
    public let place: Place
    public let text: String
    public var id: String { "\(sourceID):\(ordinal)" }
}

/// Sources, passages and the search index in one encrypted database.
/// A lock serializes the single connection, so it can be shared between threads.
public final class Library: @unchecked Sendable {
    public static let queryByteLimit = 2048
    private static let version = 1

    private var handle: OpaquePointer?
    private let lock = NSLock()

    /// Opens the library, creating it when the file does not exist. Fails closed on a wrong key.
    public init(file: URL, key: Data) throws {
        guard key.count == 32 else { throw LibraryError.unreadable }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(file.path, &handle, flags, nil)
        do {
            guard status == SQLITE_OK else { throw Self.error(status) }
            sqlite3_busy_timeout(handle, 2000)
            let hex = key.map { String(format: "%02x", $0) }.joined()
            try execute("PRAGMA key = \"x'\(hex)'\"")
            // A plain SQLite library would ignore the key and write readable text.
            guard let cipher = try rows("PRAGMA cipher_version", read: { $0.text(0) }).first, !cipher.isEmpty else {
                throw LibraryError.cipher
            }
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA foreign_keys = ON")
            try execute("PRAGMA secure_delete = ON")
            try migrate()
        } catch {
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close_v2(handle) }

    private func migrate() throws {
        let current = try rows("PRAGMA user_version", read: { $0.int(0) }).first ?? 0
        guard current <= Self.version else { throw LibraryError.newer }
        guard current < 1 else { return }
        try transaction {
            // Another copy of the app may have created the tables while this one waited.
            guard try rows("PRAGMA user_version", read: { $0.int(0) }).first == 0 else { return }
            try execute("""
            CREATE TABLE source(
                id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL UNIQUE,
                kind TEXT NOT NULL CHECK(kind IN ('note', 'fact', 'text', 'pdf')),
                title TEXT NOT NULL, fingerprint TEXT NOT NULL,
                length INTEGER NOT NULL, unread INTEGER NOT NULL
            );
            CREATE TABLE original(
                source_id TEXT PRIMARY KEY NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                bytes BLOB NOT NULL
            );
            CREATE TABLE passage(
                id INTEGER PRIMARY KEY,
                source_id TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL, unit TEXT NOT NULL,
                first INTEGER NOT NULL, last INTEGER NOT NULL,
                title TEXT NOT NULL, heading TEXT NOT NULL, text TEXT NOT NULL,
                UNIQUE(source_id, ordinal)
            );
            CREATE VIRTUAL TABLE passage_index USING fts5(
                text, heading, title, content='passage', content_rowid='id',
                tokenize='porter unicode61 remove_diacritics 2'
            );
            INSERT INTO passage_index(passage_index, rank) VALUES('secure-delete', 1);
            CREATE TRIGGER passage_added AFTER INSERT ON passage BEGIN
                INSERT INTO passage_index(rowid, text, heading, title)
                VALUES (new.id, new.text, new.heading, new.title);
            END;
            CREATE TRIGGER passage_removed AFTER DELETE ON passage BEGIN
                INSERT INTO passage_index(passage_index, rowid, text, heading, title)
                VALUES ('delete', old.id, old.text, old.heading, old.title);
            END;
            PRAGMA user_version = 1;
            """)
        }
    }

    // MARK: Sources

    /// Notes and facts, in the order they were added, with their full text.
    public func sources() throws -> [KnowledgeSource] {
        try locked {
            try rows("""
            SELECT s.id, s.kind, s.title, s.fingerprint, o.bytes FROM source s
            JOIN original o ON o.source_id = s.id WHERE s.kind IN ('note', 'fact') ORDER BY s.position
            """) { row in
                guard let kind = KnowledgeSource.Kind(rawValue: row.text(1)),
                      let text = String(data: row.data(4), encoding: .utf8) else { throw LibraryError.unreadable }
                return KnowledgeSource(id: try row.uuid(0), kind: kind, title: row.text(2),
                                       text: text, fingerprint: row.text(3))
            }
        }
    }

    public func documents() throws -> [LibraryDocument] {
        try locked {
            try rows("""
            SELECT id, title, kind, fingerprint, length, unread FROM source
            WHERE kind IN ('text', 'pdf') ORDER BY position
            """) { row in
                guard let format = LibraryDocument.Format(rawValue: row.text(2)) else { throw LibraryError.unreadable }
                return LibraryDocument(id: try row.uuid(0), title: row.text(1), format: format,
                                       fingerprint: row.text(3), length: row.int(4), unreadPages: row.int(5))
            }
        }
    }

    public func add(_ source: KnowledgeSource, replacing old: UUID? = nil) throws {
        try locked { try transaction { try insert(source, replacing: old) } }
    }

    /// Copies sources from an earlier history file. Running it twice adds nothing twice.
    /// Every record is read back and compared before the copy is committed.
    public func adopt(_ sources: [KnowledgeSource]) throws {
        try locked {
            try transaction {
                for source in sources {
                    let exists = try rows("SELECT 1 FROM source WHERE id = ?", [.text(source.id.uuidString)]) { _ in true }
                    if exists.isEmpty { try insert(source, replacing: nil) }
                    let saved = try rows("""
                    SELECT s.kind, s.title, s.fingerprint, o.bytes FROM source s
                    JOIN original o ON o.source_id = s.id WHERE s.id = ?
                    """, [.text(source.id.uuidString)]) {
                        $0.text(0) == source.kind.rawValue && $0.text(1) == source.title
                            && $0.text(2) == source.fingerprint && $0.data(3) == Data(source.text.utf8)
                    }
                    guard saved == [true] else { throw LibraryError.unreadable }
                }
            }
        }
    }

    @discardableResult
    public func add(_ document: ImportedDocument) throws -> UUID {
        let id = UUID()
        try locked {
            try transaction {
                let copies = try rows("SELECT title FROM source WHERE fingerprint = ?",
                                      [.text(document.fingerprint)]) { $0.text(0) }
                if let title = copies.first { throw LibraryError.duplicate(title) }
                try insert(id: id, kind: document.format.rawValue, title: document.title,
                           fingerprint: document.fingerprint, bytes: document.original,
                           length: document.length, unread: document.unreadPages,
                           passages: document.passages, position: nil)
            }
        }
        return id
    }

    /// Removes the source with its original, passages and index entries.
    public func delete(_ id: UUID) throws {
        try locked {
            try transaction {
                try execute("DELETE FROM source WHERE id = ?", [.text(id.uuidString)])
                guard sqlite3_changes(handle) == 1 else { throw LibraryError.missing }
            }
        }
    }

    public func original(of id: UUID) throws -> Data {
        try locked {
            guard let bytes = try rows("SELECT bytes FROM original WHERE source_id = ?", [.text(id.uuidString)],
                                       read: { $0.data(0) }).first else { throw LibraryError.missing }
            return bytes
        }
    }

    private func insert(_ source: KnowledgeSource, replacing old: UUID?) throws {
        var position: Int?
        if let old {
            position = try rows("SELECT position FROM source WHERE id = ? AND kind = ?",
                                [.text(old.uuidString), .text(source.kind.rawValue)]) { $0.int(0) }.first
            guard position != nil else { throw LibraryError.missing }
            try execute("DELETE FROM source WHERE id = ?", [.text(old.uuidString)])
        }
        let sections = source.lines.enumerated().map { TextSection(number: $0 + 1, text: String($1)) }
        try insert(id: source.id, kind: source.kind.rawValue, title: source.title,
                   fingerprint: source.fingerprint, bytes: Data(source.text.utf8),
                   length: sections.count, unread: 0,
                   passages: PassageSplitter.split(sections, unit: .line), position: position)
    }

    private func insert(id: UUID, kind: String, title: String, fingerprint: String, bytes: Data,
                        length: Int, unread: Int, passages: [PassageDraft], position: Int?) throws {
        let next = try position ?? rows("SELECT coalesce(max(position), 0) + 1 FROM source") { $0.int(0) }[0]
        try execute("INSERT INTO source VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [.text(id.uuidString), .int(next), .text(kind), .text(title), .text(fingerprint),
                     .int(length), .int(unread)])
        try execute("INSERT INTO original VALUES (?, ?)", [.text(id.uuidString), .data(bytes)])
        let statement = try prepare("""
        INSERT INTO passage(source_id, ordinal, unit, first, last, title, heading, text) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(statement) }
        for (ordinal, passage) in passages.enumerated() {
            sqlite3_reset(statement)
            try bind([.text(id.uuidString), .int(ordinal), .text(passage.place.unit.rawValue),
                      .int(passage.place.start), .int(passage.place.end), .text(title),
                      .text(passage.heading), .text(passage.text)], to: statement)
            let status = sqlite3_step(statement)
            guard status == SQLITE_DONE else { throw Self.error(status) }
        }
    }

    // MARK: Search

    private static let columns = "p.source_id, p.ordinal, p.title, p.heading, p.unit, p.first, p.last, p.text"

    /// Best passages for a question, taken only from the sources in scope.
    public func search(_ query: String, scope: Set<UUID>, limit: Int) throws -> [Passage] {
        guard !scope.isEmpty, let match = SearchTerms.match(query) else { return [] }
        return try locked {
            try rows("""
            SELECT \(Self.columns) FROM passage_index JOIN passage p ON p.id = passage_index.rowid
            WHERE passage_index MATCH ? AND p.source_id IN (SELECT value FROM json_each(?))
            ORDER BY bm25(passage_index, 1.0, 1.5, 1.5), p.id LIMIT ?
            """, [.text(match), .text(try Self.list(scope)), .int(limit)], read: Self.passage)
        }
    }

    public func passages(of id: UUID, limit: Int = -1) throws -> [Passage] {
        try locked {
            try rows("SELECT \(Self.columns) FROM passage p WHERE p.source_id = ? ORDER BY p.ordinal LIMIT ?",
                     [.text(id.uuidString), .int(limit)], read: Self.passage)
        }
    }

    public func passage(of id: UUID, ordinal: Int) throws -> Passage? {
        try locked {
            try rows("SELECT \(Self.columns) FROM passage p WHERE p.source_id = ? AND p.ordinal = ?",
                     [.text(id.uuidString), .int(ordinal)], read: Self.passage).first
        }
    }

    private static func list(_ ids: Set<UUID>) throws -> String {
        String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
    }

    private static func passage(_ row: Row) throws -> Passage {
        guard let unit = Place.Unit(rawValue: row.text(4)) else { throw LibraryError.unreadable }
        return Passage(sourceID: try row.uuid(0), ordinal: row.int(1), title: row.text(2), heading: row.text(3),
                       place: Place(unit: unit, start: row.int(5), end: row.int(6)), text: row.text(7))
    }

    // MARK: SQLite

    private enum Value {
        case text(String), int(Int), data(Data)
    }

    private struct Row {
        let statement: OpaquePointer?

        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }

        func text(_ column: Int32) -> String { String(decoding: data(column), as: UTF8.self) }

        func data(_ column: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }

        func uuid(_ column: Int32) throws -> UUID {
            guard let id = UUID(uuidString: text(column)) else { throw LibraryError.unreadable }
            return id
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private static func error(_ status: Int32) -> LibraryError {
        switch status & 0xff {
        case SQLITE_NOTADB: return .unreadable
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy
        case SQLITE_FULL: return .full
        default: return .database(status)
        }
    }

    private func execute(_ sql: String) throws {
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw Self.error(status) }
    }

    private func execute(_ sql: String, _ values: [Value]) throws {
        _ = try rows(sql, values) { _ in }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK else { throw Self.error(status) }
        return statement
    }

    private func bind(_ values: [Value], to statement: OpaquePointer?) throws {
        // SQLite copies each value before the call returns.
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .int(let number):
                status = sqlite3_bind_int64(statement, position, Int64(number))
            case .text(let text):
                status = sqlite3_bind_text(statement, position, text, Int32(text.utf8.count), copy)
            case .data(let data):
                status = data.withUnsafeBytes { bytes in
                    bytes.isEmpty ? sqlite3_bind_zeroblob(statement, position, 0) :
                        sqlite3_bind_blob64(statement, position, bytes.baseAddress, UInt64(bytes.count), copy)
                }
            }
            guard status == SQLITE_OK else { throw Self.error(status) }
        }
    }

    private func rows<T>(_ sql: String, _ values: [Value] = [], read: (Row) throws -> T) throws -> [T] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var result: [T] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw Self.error(status) }
            result.append(try read(Row(statement: statement)))
        }
    }
}

enum SearchTerms {
    private static let commonWords: Set<String> = [
        "a", "about", "an", "and", "any", "are", "as", "at", "be", "by", "can", "could", "did", "do", "does",
        "for", "from", "had", "has", "have", "how", "i", "in", "is", "it", "its", "me", "my", "of", "on", "or",
        "our", "please", "should", "that", "the", "their", "there", "these", "this", "those", "to", "was", "we",
        "were", "what", "when", "where", "which", "who", "why", "will", "with", "would", "you", "your"
    ]

    /// An FTS5 expression that matches any keyword. Quoting keeps an ID such as A-17 together
    /// as a phrase and stops question text from being read as search syntax.
    static func match(_ query: String) -> String? {
        guard query.utf8.count <= Library.queryByteLimit else { return nil }
        var seen = Set<String>()
        let terms = query.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "-" }
            .map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } && !commonWords.contains($0) && seen.insert($0).inserted }
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"\($0)\"" }.joined(separator: " OR ")
    }
}
