import ChatCore
import CryptoKit
import Foundation

/// Tries this build on a copy of a home before the home itself is upgraded, which can't be undone.
public enum UpgradeRehearsal {
    public struct Result: Equatable, Sendable {
        public internal(set) var people = 0, chats = 0, messages = 0, files = 0
    }

    enum Problem: LocalizedError {
        case noHome, damaged(String), changed(String)

        var errorDescription: String? {
            switch self {
            case .noHome: return "There is no saved home in this folder."
            case .damaged(let file): return "\(file) is damaged."
            case .changed(let file): return "The upgrade lost something in \(file)."
            }
        }
    }

    /// Copies `folder` once more, upgrades that second copy, compares it with the first and removes it.
    /// `folder` itself is only read. No server may be using it.
    public static func run(on folder: URL, key: Data) throws -> Result {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.appendingPathComponent(HomeStore.file).path)
                || HomeStore.isRestoreDecided(in: folder) else { throw Problem.noHome }
        let trial = folder.deletingLastPathComponent().appendingPathComponent("trial-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: trial) }
        try files.copyItem(at: folder, to: trial)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: trial.path)
        try HomeStore.finishRestore(in: trial, key: key)

        func exists(_ name: String) -> Bool { files.fileExists(atPath: trial.appendingPathComponent(name).path) }
        let before = try rows(in: trial, key: key)
        // Chats and files are only upgraded when someone uses them, so each one is opened here.
        do {
            let store = try HomeStore(folder: trial, key: key)
            // Opening the home finishes removing deleted projects, with their files.
            for name in before.keys where name != HomeStore.file && exists(name) {
                if name.hasPrefix("chats-") {
                    guard let person = UUID(uuidString: String(name.dropFirst(6).dropLast(6))) else { continue }
                    _ = try store.opening { try store.openChats(of: person) }
                } else {
                    _ = try store.opening { try store.openLibrary(named: name) }
                }
            }
        }
        let after = try rows(in: trial, key: key)
        var result = Result()
        for (name, old) in before where !name.hasPrefix("project-") || exists(name) {
            guard let new = after[name], old.allSatisfy({ new[$0.key] == $0.value }) else { throw Problem.changed(name) }
            result.people += old["account"] ?? 0
            result.chats += old["chat"] ?? 0
            result.messages += old["message"] ?? 0
            result.files += old["source"] ?? 0
        }
        return result
    }

    /// How many rows each of these tables has, for every database in the folder that has them.
    private static func rows(in folder: URL, key: Data) throws -> [String: [String: Int]] {
        var found: [String: [String: Int]] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            guard let purpose = HomeStore.purpose(ofFile: name) else { continue }
            let db = try HomeStore.open(folder.appendingPathComponent(name), key: SymmetricKey(data: key), purpose: purpose)
            found[name] = try db.locked {
                guard try db.rows("PRAGMA integrity_check", read: { $0.text(0) }) == ["ok"] else { throw Problem.damaged(name) }
                var counts: [String: Int] = [:]
                for table in try db.rows("SELECT name FROM sqlite_master WHERE type = 'table'", read: { $0.text(0) })
                where ["account", "provider", "model", "chat", "message", "source", "passage"].contains(table) {
                    counts[table] = try db.rows("SELECT count(*) FROM \(table)") { $0.int(0) }[0]
                }
                return counts
            }
        }
        return found
    }
}
