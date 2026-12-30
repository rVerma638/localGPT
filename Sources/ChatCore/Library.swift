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

/// One line of a library's list, for any kind of source.
package struct LibraryEntry: Encodable, Equatable, Sendable {
    package let id: UUID
    package let kind: String
    package let title: String
    package let fingerprint: String
    package let length: Int
    package let unreadPages: Int
    package let bytes: Int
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
public final class Library: Sendable {
    public static let queryByteLimit = 2048
    private static let version = 1

    private typealias Row = CipherDatabase.Row
    package let db: CipherDatabase

    /// Opens the library, creating it when the file does not exist. Fails closed on a wrong key.
    public init(file: URL, key: Data) throws {
        db = try CipherDatabase(file: file, key: key)
        try migrate()
    }

    private func migrate() throws {
        let current = try db.rows("PRAGMA user_version", read: { $0.int(0) }).first ?? 0
        guard current <= Self.version else { throw LibraryError.newer }
        guard current < 1 else { return }
        try db.transaction {
            // Another copy of the app may have created the tables while this one waited.
            guard try db.rows("PRAGMA user_version", read: { $0.int(0) }).first == 0 else { return }
            try db.execute("""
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
        try db.locked {
            try db.rows("""
            SELECT s.id, s.kind, s.title, s.fingerprint, o.bytes, s.length FROM source s
            JOIN original o ON o.source_id = s.id WHERE s.kind IN ('note', 'fact') ORDER BY s.position
            """) { row in
                guard let kind = KnowledgeSource.Kind(rawValue: row.text(1)),
                      let text = String(data: row.data(4), encoding: .utf8) else { throw LibraryError.unreadable }
                return KnowledgeSource(id: try row.uuid(0), kind: kind, title: row.text(2),
                                       text: text, fingerprint: row.text(3), length: row.int(5))
            }
        }
    }

    public func documents() throws -> [LibraryDocument] {
        try db.locked {
            try db.rows("""
            SELECT id, title, kind, fingerprint, length, unread FROM source
            WHERE kind IN ('text', 'pdf') ORDER BY position
            """) { row in
                guard let format = LibraryDocument.Format(rawValue: row.text(2)) else { throw LibraryError.unreadable }
                return LibraryDocument(id: try row.uuid(0), title: row.text(1), format: format,
                                       fingerprint: row.text(3), length: row.int(4), unreadPages: row.int(5))
            }
        }
    }

    /// Everything in the library, without its text.
    package func entries() throws -> [LibraryEntry] {
        try db.locked {
            try db.rows("""
            SELECT s.id, s.kind, s.title, s.fingerprint, s.length, s.unread, length(o.bytes) FROM source s
            JOIN original o ON o.source_id = s.id ORDER BY s.position
            """) {
                LibraryEntry(id: try $0.uuid(0), kind: $0.text(1), title: $0.text(2), fingerprint: $0.text(3),
                             length: $0.int(4), unreadPages: $0.int(5), bytes: $0.int(6))
            }
        }
    }

    public func add(_ source: KnowledgeSource, replacing old: UUID? = nil) throws {
        try db.locked { try db.transaction { try insert(source, replacing: old) } }
    }

    /// Copies sources from an earlier history file. Running it twice adds nothing twice.
    /// Every record is read back and compared before the copy is committed.
    public func adopt(_ sources: [KnowledgeSource]) throws {
        try db.locked {
            try db.transaction {
                for source in sources {
                    let exists = try db.rows("SELECT 1 FROM source WHERE id = ?", [.text(source.id.uuidString)]) { _ in true }
                    if exists.isEmpty { try insert(source, replacing: nil) }
                    let saved = try db.rows("""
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
        try db.locked {
            try db.transaction {
                let copies = try db.rows("SELECT title FROM source WHERE fingerprint = ?",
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

    /// Adds a document under an ID that the caller chose, also when the same file is here already.
    package func add(_ document: ImportedDocument, as id: UUID) throws {
        try db.locked {
            try db.transaction {
                try insert(id: id, kind: document.format.rawValue, title: document.title,
                           fingerprint: document.fingerprint, bytes: document.original,
                           length: document.length, unread: document.unreadPages,
                           passages: document.passages, position: nil)
            }
        }
    }

    /// Removes the source with its original, passages and index entries.
    public func delete(_ id: UUID) throws {
        try db.locked {
            try db.transaction {
                try db.execute("DELETE FROM source WHERE id = ?", [.text(id.uuidString)])
                guard db.changes == 1 else { throw LibraryError.missing }
            }
        }
    }

    /// Copies a source from another library under a new ID, with the same passages, so that citations still fit. Adds
    /// nothing when that ID is here already. Its bytes are read back and compared before the copy is kept.
    package func copy(_ id: UUID, from other: Library, as new: UUID) throws {
        guard let entry = try other.entries().first(where: { $0.id == id }) else { throw LibraryError.missing }
        let bytes = try other.original(of: id)
        let passages = try other.passages(of: id).map { PassageDraft(place: $0.place, heading: $0.heading, text: $0.text) }
        try db.locked {
            try db.transaction {
                guard try db.rows("SELECT 1 FROM source WHERE id = ?", [.text(new.uuidString)], read: { _ in true }).isEmpty else { return }
                try insert(id: new, kind: entry.kind, title: entry.title, fingerprint: entry.fingerprint, bytes: bytes,
                           length: entry.length, unread: entry.unreadPages, passages: passages, position: nil)
                let saved = try db.rows("SELECT bytes FROM original WHERE source_id = ?", [.text(new.uuidString)]) { $0.data(0) }
                guard saved == [bytes] else { throw LibraryError.unreadable }
            }
        }
    }

    public func original(of id: UUID) throws -> Data {
        try db.locked {
            guard let bytes = try db.rows("SELECT bytes FROM original WHERE source_id = ?", [.text(id.uuidString)],
                                       read: { $0.data(0) }).first else { throw LibraryError.missing }
            return bytes
        }
    }

    private func insert(_ source: KnowledgeSource, replacing old: UUID?) throws {
        var position: Int?
        if let old {
            position = try db.rows("SELECT position FROM source WHERE id = ? AND kind = ?",
                                [.text(old.uuidString), .text(source.kind.rawValue)]) { $0.int(0) }.first
            guard position != nil else { throw LibraryError.missing }
            try db.execute("DELETE FROM source WHERE id = ?", [.text(old.uuidString)])
        }
        let sections = source.lines.enumerated().map { TextSection(number: $0 + 1, text: String($1)) }
        try insert(id: source.id, kind: source.kind.rawValue, title: source.title,
                   fingerprint: source.fingerprint, bytes: Data(source.text.utf8),
                   length: sections.count, unread: 0,
                   passages: PassageSplitter.split(sections, unit: .line), position: position)
    }

    private func insert(id: UUID, kind: String, title: String, fingerprint: String, bytes: Data,
                        length: Int, unread: Int, passages: [PassageDraft], position: Int?) throws {
        let next = try position ?? db.rows("SELECT coalesce(max(position), 0) + 1 FROM source") { $0.int(0) }[0]
        try db.execute("INSERT INTO source VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [.text(id.uuidString), .int(next), .text(kind), .text(title), .text(fingerprint),
                     .int(length), .int(unread)])
        try db.execute("INSERT INTO original VALUES (?, ?)", [.text(id.uuidString), .data(bytes)])
        let statement = try db.prepare("""
        INSERT INTO passage(source_id, ordinal, unit, first, last, title, heading, text) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """)
        defer { sqlite3_finalize(statement) }
        for (ordinal, passage) in passages.enumerated() {
            sqlite3_reset(statement)
            try db.bind([.text(id.uuidString), .int(ordinal), .text(passage.place.unit.rawValue),
                      .int(passage.place.start), .int(passage.place.end), .text(title),
                      .text(passage.heading), .text(passage.text)], to: statement)
            let status = sqlite3_step(statement)
            guard status == SQLITE_DONE else { throw CipherDatabase.error(status) }
        }
    }

    // MARK: Search

    private static let columns = "p.source_id, p.ordinal, p.title, p.heading, p.unit, p.first, p.last, p.text"

    /// Best passages for a question, taken only from the sources in scope.
    public func search(_ query: String, scope: Set<UUID>, limit: Int) throws -> [Passage] {
        guard !scope.isEmpty, let match = SearchTerms.match(query) else { return [] }
        return try db.locked {
            try db.rows("""
            SELECT \(Self.columns) FROM passage_index JOIN passage p ON p.id = passage_index.rowid
            WHERE passage_index MATCH ? AND p.source_id IN (SELECT value FROM json_each(?))
            ORDER BY bm25(passage_index, 1.0, 1.5, 1.5), p.id LIMIT ?
            """, [.text(match), .text(try Self.list(scope)), .int(limit)], read: Self.passage)
        }
    }

    public func passages(of id: UUID, limit: Int = -1) throws -> [Passage] {
        try db.locked {
            try db.rows("SELECT \(Self.columns) FROM passage p WHERE p.source_id = ? ORDER BY p.ordinal LIMIT ?",
                     [.text(id.uuidString), .int(limit)], read: Self.passage)
        }
    }

    /// A stretch of a long source, for reading it in parts.
    package func passages(of id: UUID, from first: Int, count: Int) throws -> [Passage] {
        try db.locked {
            try db.rows("SELECT \(Self.columns) FROM passage p WHERE p.source_id = ? AND p.ordinal >= ? ORDER BY p.ordinal LIMIT ?",
                     [.text(id.uuidString), .int(first), .int(count)], read: Self.passage)
        }
    }

    /// The passage that holds a line of a text.
    package func ordinal(of id: UUID, line: Int) throws -> Int? {
        try db.locked {
            try db.rows("SELECT ordinal FROM passage WHERE source_id = ? AND first <= ? AND last >= ? ORDER BY ordinal LIMIT 1",
                     [.text(id.uuidString), .int(line), .int(line)]) { $0.int(0) }.first
        }
    }

    public func passage(of id: UUID, ordinal: Int) throws -> Passage? {
        try db.locked {
            try db.rows("SELECT \(Self.columns) FROM passage p WHERE p.source_id = ? AND p.ordinal = ?",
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
        let terms = plain(query.lowercased())
            .split { !$0.isLetter && !$0.isNumber && $0 != "-" }
            .map(String.init)
            .filter { $0.contains { $0.isLetter || $0.isNumber } && !commonWords.contains($0) && seen.insert($0).inserted }
        guard !terms.isEmpty else { return nil }
        // A long question has enough whole words, and every spelling costs a lookup.
        return (terms + terms.filter(isWord).prefix(16).flatMap(spellings)).map { "\"\($0)\"" }.joined(separator: " OR ")
    }

    private static let joined = [("ffi", "\u{FB03}"), ("ffl", "\u{FB04}"), ("ff", "\u{FB00}"), ("fi", "\u{FB01}"), ("fl", "\u{FB02}")]

    /// The words as someone types them, when they were copied from a PDF or a web page.
    private static func plain(_ text: String) -> String {
        joined.reduce(text.replacingOccurrences(of: "\u{AD}", with: "")) { $0.replacingOccurrences(of: $1.1, with: $1.0) }
    }

    private static func isWord(_ term: String) -> Bool { term.count <= 30 && term.allSatisfy(\.isLetter) }

    /// Other ways a printed page writes a word: with joined letters, or divided over two lines. The index reads the two
    /// parts of a divided word as two words in a row.
    private static func spellings(_ word: String) -> [String] {
        let printed = joined.reduce(word) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        let divided = word.count < 6 ? [] : (2...word.count - 2).map { "\(word.prefix($0)) \(word.dropFirst($0))" }
        return (printed == word ? [] : [printed]) + divided
    }
}
