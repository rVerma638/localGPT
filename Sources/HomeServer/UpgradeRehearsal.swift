import ChatCore
import CryptoKit
import Foundation

/// Tries this build on a copy of a home before the home itself is upgraded, which can't be undone.
public enum UpgradeRehearsal {
    public struct Result: Equatable, Sendable {
        public internal(set) var people = 0, chats = 0, messages = 0, files = 0
    }

    enum Problem: LocalizedError, Equatable {
        case noHome, unfinishedRestore, link(String), damaged(String), changed(String)

        var errorDescription: String? {
            switch self {
            case .noHome: return "There is no saved home in this folder."
            case .unfinishedRestore: return "A backup is still being restored. Open the Home app you already have to finish it."
            case .link(let name): return "“\(name)” is a link or a special file, so it can’t be copied safely."
            case .damaged(let file): return "\(file) is damaged."
            case .changed(let part): return "The upgrade changed or lost something in \(part)."
            }
        }
    }

    /// Copies `folder` once more, upgrades that second copy, compares every saved row with the first and removes it.
    /// `folder` itself is only read. No server may be using it.
    public static func run(on folder: URL, key: Data) throws -> Result {
        let files = FileManager.default
        // A link would lead the upgrade out of the copy.
        try refuseLinks(in: folder)
        guard !HomeStore.isRestoreDecided(in: folder) else { throw Problem.unfinishedRestore }
        guard files.fileExists(atPath: folder.appendingPathComponent(HomeStore.file).path) else { throw Problem.noHome }
        let trial = folder.deletingLastPathComponent().appendingPathComponent("trial-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: trial) }
        try files.copyItem(at: folder, to: trial)
        try refuseLinks(in: trial)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: trial.path)

        let names = try files.contentsOfDirectory(atPath: trial.path).filter { HomeStore.purpose(ofFile: $0) != nil }
        var before: [String: [Table]] = [:]
        for name in names { before[name] = try tables(of: name, in: trial, key: key) }
        let removed = try deletedProjects(in: trial, key: key)
        func exists(_ name: String) -> Bool { files.fileExists(atPath: trial.appendingPathComponent(name).path) }
        // Chats and files are only upgraded when someone uses them, so each one is opened here.
        do {
            let store = try HomeStore(folder: trial, key: key)
            for name in names where name != HomeStore.file {
                guard exists(name) else {
                    // Opening the home finishes removing projects that were deleted, and nothing else.
                    guard removed.contains(name) else { throw Problem.changed(name) }
                    before[name] = nil
                    continue
                }
                if name.hasPrefix("chats-") {
                    guard let person = UUID(uuidString: String(name.dropFirst(6).dropLast(6))) else { continue }
                    _ = try store.opening { try store.openChats(of: person) }
                } else {
                    _ = try store.opening { try store.openLibrary(named: name) }
                }
            }
        }
        var result = Result()
        for (name, old) in before {
            guard exists(name) else { throw Problem.changed(name) }
            let new = try tables(of: name, in: trial, key: key, like: old)
            for table in old {
                guard new.contains(table) else { throw Problem.changed("\(name), \(table.name)") }
                switch table.name {
                case "account": result.people += table.rows
                case "chat": result.chats += table.rows
                case "message": result.messages += table.rows
                case "source": result.files += table.rows
                default: break
                }
            }
        }
        return result
    }

    private static func refuseLinks(in folder: URL) throws {
        func check(_ item: URL) throws {
            // Doesn't follow a link.
            let type = try FileManager.default.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeDirectory else { throw Problem.link(item.lastPathComponent) }
            guard type == .typeDirectory else { return }
            for name in try FileManager.default.contentsOfDirectory(atPath: item.path) { try check(item.appendingPathComponent(name)) }
        }
        guard FileManager.default.fileExists(atPath: folder.path) else { throw Problem.noHome }
        try check(folder)
    }

    private struct Table: Equatable {
        let name: String
        let columns: [String]
        let rows: Int
        let digest: Data
    }

    private static func open(_ name: String, in folder: URL, key: Data) throws -> CipherDatabase {
        guard let purpose = HomeStore.purpose(ofFile: name) else { throw HomeError.storage }
        return try HomeStore.open(folder.appendingPathComponent(name), key: SymmetricKey(data: key), purpose: purpose)
    }

    private static func deletedProjects(in folder: URL, key: Data) throws -> Set<String> {
        let db = try open(HomeStore.file, in: folder, key: key)
        return try db.locked {
            guard try !db.rows("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'project'", read: { _ in true }).isEmpty else { return [] }
            return Set(try db.rows("SELECT id FROM project WHERE deleted = 1") { HomeStore.projectFile(try $0.uuid(0)) })
        }
    }

    /// Every table with a digest of its rows. With `like`, only those tables and the columns they had, because an
    /// upgrade may add to them.
    private static func tables(of file: String, in folder: URL, key: Data, like old: [Table]? = nil) throws -> [Table] {
        let db = try open(file, in: folder, key: key)
        return try db.locked {
            guard try db.rows("PRAGMA integrity_check", read: { $0.text(0) }) == ["ok"],
                  try db.rows("PRAGMA foreign_key_check", read: { _ in true }).isEmpty else { throw Problem.damaged(file) }
            // The search index is made from the passages.
            let names = try db.rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") { $0.text(0) }
                .filter { !$0.hasPrefix("sqlite_") && !$0.hasPrefix("passage_index") }
            return try names.compactMap { name in
                let earlier = old?.first { $0.name == name }
                if old != nil, earlier == nil { return nil }
                let present = try db.rows("SELECT name FROM pragma_table_info('\(name)')") { $0.text(0) }
                let columns = earlier?.columns ?? present
                guard Set(columns).isSubset(of: present) else { throw Problem.changed("\(file), \(name)") }
                let values = columns.map { column -> String in
                    // A reply that was cut off becomes a failed one with a note. That is meant to happen.
                    guard name == "message", file.hasPrefix("chats-") else { return "\"\(column)\"" }
                    if column == "state" { return "CASE state WHEN 'pending' THEN 'failed' ELSE state END" }
                    if column == "note" { return "CASE WHEN state IN ('pending', 'failed') THEN '' ELSE note END" }
                    return "\"\(column)\""
                }
                var hash = SHA256(), count = 0
                let selected = values.map { "typeof(\($0)), \($0)" }.joined(separator: ", ")
                _ = try db.rows("SELECT \(selected) FROM \"\(name)\" ORDER BY rowid") { row in
                    count += 1
                    for index in 0..<Int32(columns.count * 2) {
                        let data = row.data(index)
                        // With its length, so that text can't move from one column to the next unnoticed.
                        hash.update(data: Data("\(data.count):".utf8))
                        hash.update(data: data)
                    }
                }
                return Table(name: name, columns: columns, rows: count, digest: Data(hash.finalize()))
            }
        }
    }
}
