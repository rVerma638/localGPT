import Foundation
import SQLCipher

/// One encrypted SQLite file. Callers hold `locked` around each use of the single connection,
/// so it can be shared between threads.
package final class CipherDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSLock()

    /// Opens the file, creating it when it does not exist. Fails closed on a wrong key.
    package init(file: URL, key: Data) throws {
        guard key.count == 32 else { throw LibraryError.unreadable }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(file.path, &handle, flags, nil)
        do {
            guard status == SQLITE_OK else { throw Self.error(status) }
            sqlite3_busy_timeout(handle, 2000)
            try execute("PRAGMA key = \"x'\(Self.hex(key))'\"")
            // A plain SQLite library would ignore the key and write readable text.
            guard let cipher = try rows("PRAGMA cipher_version", read: { $0.text(0) }).first, !cipher.isEmpty else {
                throw LibraryError.cipher
            }
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA foreign_keys = ON")
            try execute("PRAGMA secure_delete = ON")
        } catch {
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
    }

    private static func hex(_ key: Data) -> String { key.map { String(format: "%02x", $0) }.joined() }

    /// Encrypts the whole file again with another key, in one transaction of its own.
    package func rekey(_ key: Data) throws {
        guard key.count == 32 else { throw LibraryError.unreadable }
        try execute("PRAGMA rekey = \"x'\(Self.hex(key))'\"")
        // Still readable with the new key.
        _ = try rows("SELECT count(*) FROM sqlite_master") { $0.int(0) }
    }

    deinit { sqlite3_close_v2(handle) }

    package var changes: Int { Int(sqlite3_changes(handle)) }

    package enum Value {
        case text(String), int(Int), data(Data)
    }

    package struct Row {
        fileprivate let statement: OpaquePointer?

        package func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }

        package func text(_ column: Int32) -> String { String(decoding: data(column), as: UTF8.self) }

        package func data(_ column: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }

        package func uuid(_ column: Int32) throws -> UUID {
            guard let id = UUID(uuidString: text(column)) else { throw LibraryError.unreadable }
            return id
        }
    }

    package func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    package func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    package static func error(_ status: Int32) -> LibraryError {
        switch status & 0xff {
        case SQLITE_NOTADB: return .unreadable
        case SQLITE_BUSY, SQLITE_LOCKED: return .busy
        case SQLITE_FULL: return .full
        default: return .database(status)
        }
    }

    package func execute(_ sql: String) throws {
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw Self.error(status) }
    }

    package func execute(_ sql: String, _ values: [Value]) throws {
        _ = try rows(sql, values) { _ in }
    }

    package func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK else { throw Self.error(status) }
        return statement
    }

    package func bind(_ values: [Value], to statement: OpaquePointer?) throws {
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

    package func rows<T>(_ sql: String, _ values: [Value] = [], read: (Row) throws -> T) throws -> [T] {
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
