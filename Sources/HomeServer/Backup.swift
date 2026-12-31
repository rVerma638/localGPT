import ChatCore
import CryptoKit
import Foundation

/// A backup is one file: a sealed list of contents, then the databases. The databases are encrypted with a key made for
/// this file, and the sealed list holds that key, so the printed backup code is all a new Mac needs. Backups from before
/// that hold the home's main key instead. They open the same way.
struct BackupFormat {
    private static let magic = Data("localGPT Home backup 1\n".utf8)
    private static let listLimit = 4 * 1024 * 1024
    private static let chunk = 1024 * 1024

    struct Contents: Codable {
        struct File: Codable {
            let name: String
            let size: Int
            let digest: Data
        }

        let key: Data
        let made: Date
        let files: [File]
    }

    static let damaged = HomeError.invalid("This backup is damaged or incomplete. Try another copy of the file.")
    static let wrongCode = HomeError.invalid("This code doesn’t open this backup, or the file isn’t a localGPT Home backup.")

    private static func seal(_ code: String, _ salt: Data) -> SymmetricKey {
        // The code carries 125 random bits, so it needs no slow hash.
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(PrintedCode.plain(code).utf8)), salt: salt,
                               info: Data("localGPT/home/backup/1".utf8), outputByteCount: 32)
    }

    static func header(_ contents: Contents, code: String) throws -> Data {
        let salt = Data.random(16)
        guard let sealed = try AES.GCM.seal(try JSONEncoder().encode(contents), using: seal(code, salt)).combined else {
            throw HomeError.storage
        }
        var size = UInt32(sealed.count).bigEndian
        return magic + salt + Data(bytes: &size, count: 4) + sealed
    }

    static func digest(of file: URL) throws -> (size: Int, digest: Data) {
        var hash = SHA256(), size = 0
        try read(file) {
            hash.update(data: $0)
            size += $0.count
        }
        return (size, Data(hash.finalize()))
    }

    static func read(_ file: URL, _ use: (Data) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while let data = try handle.read(upToCount: chunk), !data.isEmpty { try use(data) }
    }

    /// Unpacks into an empty folder. Every byte is checked against the sealed list before anything is used.
    static func unpack(_ backup: URL, code: String, into folder: URL) throws -> Contents {
        let input = try FileHandle(forReadingFrom: backup)
        defer { try? input.close() }
        func take(_ count: Int, _ problem: HomeError) throws -> Data {
            guard let data = try input.read(upToCount: count), data.count == count else { throw problem }
            return data
        }
        guard try take(magic.count, wrongCode) == magic else { throw wrongCode }
        let salt = try take(16, damaged)
        let size = try take(4, damaged).reduce(0) { $0 << 8 | Int($1) }
        guard (1...listLimit).contains(size) else { throw damaged }
        let sealed = try take(size, damaged)
        guard let box = try? AES.GCM.SealedBox(combined: sealed), let list = try? AES.GCM.open(box, using: seal(code, salt)),
              let contents = try? JSONDecoder().decode(Contents.self, from: list), contents.key.count == 32 else { throw wrongCode }
        guard contents.files.contains(where: { $0.name == HomeStore.file }),
              Set(contents.files.map(\.name)).count == contents.files.count else { throw damaged }
        for file in contents.files {
            guard HomeStore.purpose(ofFile: file.name) != nil, file.size >= 0 else { throw damaged }
            let target = folder.appendingPathComponent(file.name)
            guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw HomeError.storage
            }
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }
            var hash = SHA256(), left = file.size
            while left > 0 {
                guard let data = try input.read(upToCount: min(chunk, left)), !data.isEmpty else { throw damaged }
                hash.update(data: data)
                try output.write(contentsOf: data)
                left -= data.count
            }
            guard Data(hash.finalize()) == file.digest else { throw damaged }
        }
        guard try (input.read(upToCount: 1) ?? Data()).isEmpty else { throw damaged }
        return contents
    }
}

/// Codes meant for paper: 25 characters that are hard to confuse, in groups of five.
enum PrintedCode {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func random() -> String {
        let characters = Data.random(25).map { alphabet[Int($0) % 32] }
        return stride(from: 0, to: 25, by: 5).map { String(characters[$0..<$0 + 5]) }.joined(separator: "-")
    }

    /// Forgives spaces, dashes, small letters and the usual misreadings.
    static func plain(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
            .replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "I", with: "1").replacingOccurrences(of: "L", with: "1")
    }
}

/// Copies of the databases, ready to send. The folder goes away with this object.
final class PreparedBackup: Sendable {
    let header: Data
    let files: [URL]
    let size: Int
    /// The code that opens it. It can be replaced while the backup is on its way.
    let code: String
    private let folder: URL

    init(header: Data, files: [URL], size: Int, code: String, folder: URL) {
        (self.header, self.files, self.size, self.code, self.folder) = (header, files, size, code, folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

extension HomeStore {
    static let scratch = "scratch-"

    /// What a database file holds, or nil for a name this app never makes.
    static func purpose(ofFile name: String) -> String? {
        if name == file { return "home" }
        if name == libraryFile(nil) { return "files/shared" }
        guard name.hasSuffix(".v1.db"), let kind = ["chats", "files", "project", "chat-files"].first(where: { name.hasPrefix($0 + "-") }) else { return nil }
        let id = String(name.dropFirst(kind.count + 1).dropLast(6))
        return UUID(uuidString: id)?.uuidString.lowercased() == id ? "\(kind)/\(id)" : nil
    }

    static func scratchFolder(in folder: URL) throws -> URL {
        let scratch = folder.appendingPathComponent(scratch + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return scratch
    }

    /// Removes what a crash may have left behind. Call it only while holding the folder's lock.
    static func clearScratch(in folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(scratch) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Making a backup

    /// The same code opens every backup, so there is one page to keep. It is stored encrypted, and the owner can see it again.
    func backupCode(for owner: UUID, password: PasswordHash, replace: Bool) throws -> String {
        try db.locked {
            try db.transaction {
                let person = try active(owner)
                guard person.role == .owner else { throw HomeError.notYours }
                guard try hasPassword(password, id: owner) else { throw HomeError.signIn }
                let saved = try setting("backupCode")
                try note(.backupCodeShown, by: person, "", replace || saved == nil ? "new" : "")
                if let saved, !replace { return saved }
                let code = PrintedCode.random()
                try set("backupCode", to: code)
                return code
            }
        }
    }

    func backupState() throws -> (hasCode: Bool, last: Date?) {
        try db.locked {
            (try setting("backupCode") != nil,
             try setting("lastBackup").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)))
        }
    }

    /// The largest file that a restore accepts.
    static let backupLimit = 8 * 1024 * 1024 * 1024

    /// Refuses to make a file that couldn't be restored, or one for someone who isn't the owner by now. `copied` lets tests act between two copies.
    func prepareBackup(for owner: UUID, limit: Int = backupLimit, copied: (String) -> Void = { _ in }) throws -> PreparedBackup {
        func check(_ size: Int) throws {
            guard size <= limit else {
                throw HomeError.busy("This home is larger than the \(limit >> 30) GB that a backup can hold, so no backup was made. Remove what is no longer needed, then try again.")
            }
        }
        let scratch = try Self.scratchFolder(in: folder)
        do {
            // Everything is copied while nothing can change, so the parts belong to the same moment.
            let (code, names) = try holdingEverything { databases -> (String, [String]) in
                guard try active(owner).role == .owner else { throw HomeError.notYours }
                guard let code = try setting("backupCode") else { throw HomeError.busy("Make a backup code first.") }
                let names = databases.map(\.name)
                try check(names.reduce(0) { sum, name in
                    let found = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                    return sum + ((found[.size] as? NSNumber)?.intValue ?? 0)
                })
                for name in names {
                    try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: scratch.appendingPathComponent(name))
                    copied(name)
                }
                return (code, names)
            }
            // The home's own key stays out of the file. Whoever could open an earlier backup would have it, and could then
            // read a later one without its code.
            let fileKey = SymmetricKey(size: .bits256)
            var files: [BackupFormat.Contents.File] = [], size = 0
            for name in names {
                guard let purpose = Self.purpose(ofFile: name) else { throw HomeError.storage }
                let copy = try Self.open(scratch.appendingPathComponent(name), key: mainKey, purpose: purpose)
                try copy.locked { try copy.rekey(Self.derived(fileKey, purpose)) }
                let found = try BackupFormat.digest(of: scratch.appendingPathComponent(name))
                files.append(.init(name: name, size: found.size, digest: found.digest))
                size += found.size
            }
            let contents = BackupFormat.Contents(key: fileKey.withUnsafeBytes { Data($0) }, made: Date(), files: files)
            let header = try BackupFormat.header(contents, code: code)
            try check(header.count + size)
            return PreparedBackup(header: header, files: names.map(scratch.appendingPathComponent), size: header.count + size, code: code, folder: scratch)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    /// Runs `body` while no database of this home can change, be added or be opened. A write that has started finishes
    /// first, and later ones wait. No other code may hold two databases at once, or the two could wait for each other.
    private func holdingEverything<T>(_ body: ([(name: String, db: CipherDatabase)]) throws -> T) throws -> T {
        try opening {
            // The accounts first. Nobody can join after that, so the list of people is final.
            try hold(db) {
                func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
                var databases = [(name: Self.file, db: db)]
                for person in try db.rows("SELECT id FROM account ORDER BY id", read: { try $0.uuid(0) }) {
                    if exists(Self.chatFile(person)) { databases.append((Self.chatFile(person), try openChats(of: person).db)) }
                    for name in [Self.libraryFile(person), Self.chatFilesFile(person)] where exists(name) { databases.append((name, try openLibrary(named: name).db)) }
                }
                for project in try liveProjects() where exists(Self.projectFile(project)) {
                    databases.append((Self.projectFile(project), try openLibrary(named: Self.projectFile(project)).db))
                }
                if exists(Self.libraryFile(nil)) { databases.append((Self.libraryFile(nil), try openLibrary(of: nil).db)) }
                func holdRest(_ index: Int) throws -> T {
                    guard index < databases.count else { return try body(databases) }
                    return try hold(databases[index].db) { try holdRest(index + 1) }
                }
                return try holdRest(1)
            }
        }
    }

    /// A write transaction with nothing written yet: the file is complete, and nobody else can change it.
    private func hold<T>(_ database: CipherDatabase, _ body: () throws -> T) throws -> T {
        try database.locked { try database.transaction(body) }
    }

    func backupSent(by owner: Account, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                guard try active(owner.id).role == .owner else { throw HomeError.notYours }
                try set("lastBackup", to: String(Int(now.timeIntervalSince1970)))
                try note(.backupMade, by: owner)
            }
        }
    }

    // MARK: Restoring one

    /// Gets a backup ready to take the place of a home that has no owner yet: every part is checked, encrypted again
    /// with this Mac's own key, and opened. The home's own files are not touched.
    static func prepareRestore(_ backup: URL, code: String, in folder: URL, key: Data) throws -> PreparedRestore {
        let prepared = PreparedRestore(scratch: try scratchFolder(in: folder), folder: folder, key: key)
        let scratch = prepared.scratch
        let contents = try BackupFormat.unpack(backup, code: code, into: scratch)
        for file in contents.files {
            guard let purpose = purpose(ofFile: file.name) else { throw BackupFormat.damaged }
            let database = try open(scratch.appendingPathComponent(file.name), key: SymmetricKey(data: contents.key), purpose: purpose)
            try database.locked { try database.rekey(derived(SymmetricKey(data: key), purpose)) }
        }
        do {
            let restored = try HomeStore(folder: scratch, key: key)
            guard try restored.hasOwner() else { throw BackupFormat.damaged }
            for person in try restored.people() {
                _ = try restored.chats(of: Account(id: person.id, name: person.name, role: person.role))
                _ = try restored.library(of: person.id)
            }
            _ = try restored.library(of: nil)
            for project in try restored.db.locked({ try restored.liveProjects() }) { _ = try restored.library(ofProject: project) }
            try restored.db.locked {
                try restored.db.transaction {
                    // Everyone signs in again, and links that were still out no longer work.
                    try restored.db.execute("DELETE FROM session; DELETE FROM link;")
                    // The old Mac may still be running these. Each person starts their own again here.
                    try restored.db.execute("UPDATE schedule SET state = 'paused' WHERE state = 'active'")
                    try restored.db.execute("UPDATE task SET state = 'paused' WHERE state = 'active'")
                    // A yes was for that Mac.
                    try restored.db.execute("DELETE FROM approval")
                    // It may still be making backups too, and neither may delete the other's.
                    try restored.db.execute("DELETE FROM setting WHERE name IN ('backupPlan', 'backupShelf')")
                    let owner = try restored.db.rows("SELECT id, name, role FROM account WHERE role = 'owner'", read: account)[0]
                    try restored.note(.restored, by: owner)
                }
            }
        } catch LibraryError.newer {
            throw HomeError.invalid("This backup was made by a newer localGPT Home. Update localGPT Home on this Mac, then restore it again.")
        }
        return prepared
    }
}

/// A checked and converted backup beside the home's own files. The folder it waits in goes away with this object.
final class PreparedRestore {
    fileprivate let scratch: URL
    private let folder: URL
    private let key: Data

    fileprivate init(scratch: URL, folder: URL, key: Data) { (self.scratch, self.folder, self.key) = (scratch, folder, key) }

    deinit { try? FileManager.default.removeItem(at: scratch) }

    /// Quick: it only renames. Giving the folder its final name decides it. A crash before that leaves the home empty,
    /// and after it the next start finishes the work. `step` lets tests stop at every point between.
    func install(step: (String) throws -> Void = { _ in }) throws -> HomeStore {
        // On disk before the decision is, in case the power fails.
        for name in try FileManager.default.contentsOfDirectory(atPath: scratch.path) { try flush(scratch.appendingPathComponent(name)) }
        try flush(scratch)
        try HomeStore.setAsideStrays(in: folder)
        try step("cleared")
        try HomeStore.move(scratch, to: folder.appendingPathComponent(HomeStore.decided))
        do {
            try flush(folder)
            try step("decided")
            try HomeStore.finishRestore(in: folder, key: key, step: step)
            return try HomeStore(folder: folder, key: key)
        } catch {
            throw HomeStore.unfinishedRestore
        }
    }
}

/// Has a file, or the names in a folder, written to disk.
func flush(_ item: URL) throws {
    let file = open(item.path, O_RDONLY)
    guard file >= 0 else { throw HomeError.storage }
    defer { close(file) }
    guard fsync(file) == 0 else { throw HomeError.storage }
}

/// Putting a restored backup in place, so that a crash at any point ends with either the whole backup or an empty home.
extension HomeStore {
    /// Exists only from the moment a restore is decided until all its files are in place.
    static let decided = "restore-decided"
    static let aside = "set-aside-"
    static let unfinishedRestore = HomeError.busy("The backup is fine, but putting it in place was interrupted. Quit localGPT Home and open it again to finish.")

    static func isRestoreDecided(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(decided).path)
    }

    static func move(_ file: URL, to target: URL) throws {
        guard rename(file.path, target.path) == 0 else { throw HomeError.storage }
    }

    /// Chats and files in a home without an owner belong to nobody who can sign in, such as those an earlier version's
    /// interrupted restore left. A new owner must not receive them, and they may be someone's only copy, so they
    /// are moved to a folder of their own instead of deleted. Call it only for a home without an owner.
    static func setAsideStrays(in folder: URL) throws {
        let strays = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { ($0 != file && purpose(ofFile: $0) != nil) || $0 == ChildGuide.fileName }
        guard !strays.isEmpty else { return }
        let target = folder.appendingPathComponent(aside + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in strays {
            // An unfinished write's journal is needed to read the database again.
            for part in [name + "-journal", name] where FileManager.default.fileExists(atPath: folder.appendingPathComponent(part).path) {
                try move(folder.appendingPathComponent(part), to: target.appendingPathComponent(part))
            }
        }
        try flush(folder)
    }

    /// Finishes a restore that was decided, and does nothing without one. It can be interrupted and run again any number
    /// of times. The accounts file goes last, so until then the home has no owner. Call it only while holding the folder's lock.
    static func finishRestore(in folder: URL, key: Data, step: (String) throws -> Void = { _ in }) throws {
        guard isRestoreDecided(in: folder) else { return }
        let staged = folder.appendingPathComponent(decided)
        let names = try FileManager.default.contentsOfDirectory(atPath: staged.path).filter { purpose(ofFile: $0) != nil }
        if names.contains(file), FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path),
           try HomeStore(folder: folder, key: key).hasOwner() {
            // Only an earlier version, which doesn't know about the restore, can have set the home up meanwhile.
            try move(staged, to: folder.appendingPathComponent(aside + UUID().uuidString))
            return
        }
        for name in names.filter({ $0 != file }).sorted() + names.filter({ $0 == file }) {
            let target = folder.appendingPathComponent(name)
            // An old journal would be applied to the new file.
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + "-journal"))
            try move(staged.appendingPathComponent(name), to: target)
            try flush(folder)
            try step(name)
        }
        try FileManager.default.removeItem(at: staged)
        try step("done")
    }
}
