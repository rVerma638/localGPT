import ChatCore
import CryptoKit
import Foundation
import Hummingbird

/// Backups that Home makes by itself, once the owner has chosen where they go and how many to keep.
struct BackupPlan: Codable, Equatable {
    enum Every: String, Codable {
        case day, week

        var seconds: TimeInterval { self == .day ? 86_400 : 7 * 86_400 }
    }

    static let keepRange = 1...60

    /// A folder that is already there. Home never makes one, so a disk that isn't connected can't be mistaken for it.
    let folder: String
    let every: Every
    let keep: Int

    var place: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    /// Checks the folder by writing to it, so a problem shows while the owner is choosing.
    static func checked(folder: String, every: Every, keep: Int, home: URL) throws -> BackupPlan {
        guard keepRange.contains(keep) else {
            throw HomeError.invalid("Keep between \(keepRange.lowerBound) and \(keepRange.upperBound) backups.")
        }
        guard folder.hasPrefix("/"), folder.utf8.count <= 1000 else {
            throw HomeError.invalid("Enter the folder’s full path, starting with a slash.")
        }
        let place = URL(fileURLWithPath: folder, isDirectory: true).resolvingSymlinksInPath()
        try checkFolder(place)
        let inside = home.resolvingSymlinksInPath().path
        guard place.path != inside, !place.path.hasPrefix(inside + "/") else {
            throw HomeError.invalid("Choose a folder outside localGPT Home’s own data, or both would be lost together.")
        }
        let probe = place.appendingPathComponent(".localGPT Home test \(UUID().uuidString)")
        guard (try? Data().write(to: probe, options: .withoutOverwriting)) != nil else {
            throw HomeError.invalid("localGPT Home can’t save files in this folder. Choose another one.")
        }
        try? FileManager.default.removeItem(at: probe)
        return BackupPlan(folder: place.path, every: every, keep: keep)
    }

    static func checkFolder(_ place: URL) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: place.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw HomeError.busy("The backup folder isn’t there. Connect its disk or choose another folder.")
        }
    }
}

/// What Home has put in the backup folder. It deletes only files listed here.
struct BackupShelf: Codable, Equatable {
    struct Kept: Codable, Equatable {
        let name: String
        let made: Date
        let size: Int
        /// SHA-256 of the whole file. Each backup has a key and a salt of its own, so this fits one file only. Without it,
        /// such as when writing never finished, nothing can prove that a file is this backup.
        var digest: String?
        /// The hidden name it is written under. It is random, so nobody else's file has it.
        var partial: String?
    }

    /// In the order they were made.
    var kept: [Kept] = []
    /// The one being made. After a crash, its name says what to tidy up.
    var pending: Kept?
    var tried: Date?
    /// Why the latest attempt failed.
    var problem: String?

    func isDue(_ plan: BackupPlan, now: Date) -> Bool {
        // A time in the future comes from a clock that was wrong.
        func passed(_ date: Date?, _ seconds: TimeInterval) -> Bool {
            guard let date else { return true }
            let since = now.timeIntervalSince(date)
            return since < 0 || since >= seconds
        }
        return problem == nil ? passed(kept.last?.made, plan.every.seconds) : passed(tried, 3600)
    }
}

extension HomeStore {
    private static let unreadable = HomeError.busy("The new backup couldn’t be read back, so it was thrown away. The earlier ones are kept. Check the disk they are on.")
    private static let changed = HomeError.busy("The backup settings changed while a backup was being made, so it was thrown away.")

    /// Call it inside `locked`.
    private func saved<T: Decodable>(_ name: String) throws -> T? {
        try setting(name).map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    /// Call it inside `locked`.
    private func save(_ value: some Encodable, _ name: String) throws {
        try set(name, to: String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }

    private func save(_ shelf: BackupShelf) throws { try db.locked { try save(shelf, "backupShelf") } }

    func backupPlan() throws -> (plan: BackupPlan?, shelf: BackupShelf) {
        try db.locked { (try saved("backupPlan"), try saved("backupShelf") ?? BackupShelf()) }
    }

    /// Nil ends the plan. Files that were made stay where they are, and Home forgets them when the folder changes.
    func setBackupPlan(_ plan: BackupPlan?, by actor: UUID) throws {
        try db.locked {
            try db.transaction {
                let owner = try active(actor)
                guard owner.role == .owner else { throw HomeError.notYours }
                let old: BackupPlan? = try saved("backupPlan")
                if let plan {
                    guard try setting("backupCode") != nil else { throw HomeError.busy("Make a backup code first.") }
                    try save(plan, "backupPlan")
                    if plan.folder != old?.folder { try save(BackupShelf(), "backupShelf") }
                } else {
                    try db.execute("DELETE FROM setting WHERE name IN ('backupPlan', 'backupShelf')")
                }
                try note(plan == nil ? .backupPlanEnded : .backupPlanChanged, by: owner)
            }
        }
    }

    /// Makes one backup in the chosen folder, reads it back the way a restore would, and only then removes the oldest
    /// ones beyond the number to keep. `step` lets tests act at every point between. Run one at a time.
    func keepBackup(now: Date = Date(), step: (String, URL) throws -> Void = { _, _ in }) throws {
        var (plan, shelf) = try backupPlan()
        guard let plan else { throw HomeError.missing("Automatic backups are off.") }
        do {
            try BackupPlan.checkFolder(plan.place)
            tidy(&shelf, in: plan.place)
            try save(shelf)
            shelf = try makeBackup(plan, shelf, now: now, step: step)
        } catch {
            // Our own words only. A system error can name files.
            let problem = (error as? HomeError)?.localizedDescription ?? "The backup couldn’t be saved. The disk may be full or disconnected."
            try? db.locked {
                try db.transaction {
                    // Settings that changed meanwhile have a shelf of their own.
                    guard try saved("backupPlan") == plan, var latest: BackupShelf = try saved("backupShelf") else { return }
                    (latest.tried, latest.problem) = (now, problem)
                    try save(latest, "backupShelf")
                }
            }
            throw error as? HomeError ?? HomeError.busy(problem)
        }
        prune(plan, shelf, step: step)
    }

    /// Clears up after a crash. A file with its final name had passed every check, so it counts as kept.
    private func tidy(_ shelf: inout BackupShelf, in place: URL) {
        guard let pending = shelf.pending else { return }
        if let partial = pending.partial { try? FileManager.default.removeItem(at: place.appendingPathComponent(partial)) }
        if case .ours = look(pending, in: place) {
            var whole = pending
            whole.partial = nil
            shelf.kept.append(whole)
        }
        shelf.pending = nil
    }

    /// Which file is at a place, and since when it is as it is. Reading it doesn't change this.
    private struct Stamp: Equatable {
        let disk: Int?
        let file: Int?
        let size: Int?
        let changed: Date?

        /// Nil when there is nothing, or something other than a plain file. Links aren't followed.
        init?(_ file: URL) {
            guard let found = try? FileManager.default.attributesOfItem(atPath: file.path), found[.type] as? FileAttributeType == .typeRegular else { return nil }
            (disk, self.file) = ((found[.systemNumber] as? NSNumber)?.intValue, (found[.systemFileNumber] as? NSNumber)?.intValue)
            (size, changed) = ((found[.size] as? NSNumber)?.intValue, found[.modificationDate] as? Date)
        }
    }

    private enum Look {
        /// Every byte is as Home wrote it, in the file with this stamp.
        case ours(Stamp)
        /// Gone, or something else.
        case notOurs
        /// It couldn't be read, so nothing is known.
        case unclear
    }

    private func look(_ backup: BackupShelf.Kept, in place: URL) -> Look {
        let file = place.appendingPathComponent(backup.name)
        guard let digest = backup.digest, let stamp = Stamp(file), stamp.size == backup.size else { return .notOurs }
        guard let found = try? BackupFormat.digest(of: file), Stamp(file) == stamp else { return .unclear }
        return Self.hex(found.digest) == digest ? .ours(stamp) : .notOurs
    }

    private static func hex(_ digest: Data) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private static func name(_ now: Date, in place: URL) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = "localGPT Home " + format.string(from: now)
        for number in 1... {
            let name = base + (number == 1 ? "" : " \(number)") + ".localgpthome"
            if !FileManager.default.fileExists(atPath: place.appendingPathComponent(name).path) { return name }
        }
        return base
    }

    private func makeBackup(_ plan: BackupPlan, _ shelf: BackupShelf, now: Date, step: (String, URL) throws -> Void) throws -> BackupShelf {
        let owner = try db.locked { try db.rows("SELECT id FROM account WHERE role = 'owner'") { try $0.uuid(0) } }
        guard let owner = owner.first else { throw HomeError.notYours }
        let backup = try prepareBackup(for: owner)
        let hidden = ".localGPT Home \(UUID().uuidString).partial"
        var made = BackupShelf.Kept(name: Self.name(now, in: plan.place), made: now, size: backup.size, partial: hidden)
        let target = plan.place.appendingPathComponent(made.name), partial = plan.place.appendingPathComponent(hidden)
        func announce() throws {
            try db.locked {
                try db.transaction {
                    guard try saved("backupPlan") == plan else { throw Self.changed }
                    var next = shelf
                    next.pending = made
                    try save(next, "backupShelf")
                }
            }
        }
        try announce()
        let output = try createFile(partial)
        defer { try? FileManager.default.removeItem(at: partial) }
        made.digest = try write(backup, to: output)
        // Known before the file gets its name, so a crash right after that still finds it.
        try announce()
        try step("written", partial)
        // The whole path of a restore, on a copy: the sealed list, every byte, every database.
        do {
            _ = try Self.prepareRestore(partial, code: backup.code, in: folder, key: mainKey.withUnsafeBytes { Data($0) })
        } catch let error as HomeError where error == BackupFormat.damaged || error == BackupFormat.wrongCode {
            throw Self.unreadable
        }
        try step("checked", partial)
        var next = shelf
        made.partial = nil
        next.kept.append(made)
        try db.locked {
            try db.transaction {
                // Making it took time. A new owner or code means nobody who should could open it.
                let person = try active(owner)
                guard person.role == .owner, try saved("backupPlan") == plan, try setting("backupCode") == backup.code else { throw Self.changed }
                guard !FileManager.default.fileExists(atPath: target.path) else { throw Self.changed }
                (next.pending, next.tried, next.problem) = (nil, now, nil)
                try save(next, "backupShelf")
                try set("lastBackup", to: String(Int(now.timeIntervalSince1970)))
                try note(.backupKept, by: person)
                // Unlike `move`, this never replaces a file that has just appeared there.
                try FileManager.default.moveItem(at: partial, to: target)
            }
        }
        // Not every disk can do this for a folder, and the file itself is already written.
        try? flush(plan.place)
        try step("kept", target)
        return next
    }

    /// Returns the digest of what was written, so a disk that changes it is noticed.
    private func write(_ backup: PreparedBackup, to output: FileHandle) throws -> String {
        defer { try? output.close() }
        var hash = SHA256()
        func add(_ data: Data) throws {
            hash.update(data: data)
            try output.write(contentsOf: data)
        }
        try add(backup.header)
        for part in backup.files { try BackupFormat.read(part, add) }
        try output.synchronize()
        withExtendedLifetime(backup) {}
        return Self.hex(Data(hash.finalize()))
    }

    /// Runs only after a new backup was kept. A file is removed only when every byte of it is still what Home wrote. One
    /// that is something else now is left alone and forgotten. One that can't be read is left alone and looked at again
    /// after the next backup.
    private func prune(_ plan: BackupPlan, _ shelf: BackupShelf, step: (String, URL) throws -> Void) {
        for backup in shelf.kept.dropLast(plan.keep) {
            let file = plan.place.appendingPathComponent(backup.name), found = look(backup, in: plan.place)
            if case .unclear = found { continue }
            do {
                try step("pruning", file)
                try db.locked {
                    try db.transaction {
                        // Reading it took time. The owner may have chosen to keep more, or none of this may be theirs any more.
                        guard try saved("backupPlan") == plan, var latest: BackupShelf = try saved("backupShelf"),
                              let index = latest.kept.firstIndex(of: backup), latest.kept.count > plan.keep else { throw Self.changed }
                        if case .ours(let stamp) = found {
                            // Someone may have put another file there since.
                            guard Stamp(file) == stamp else { return }
                            try FileManager.default.removeItem(at: file)
                        }
                        latest.kept.remove(at: index)
                        try save(latest, "backupShelf")
                    }
                }
            } catch { return }
        }
    }
}

/// Lets one automatic backup run at a time.
actor BackupDesk {
    private var isBusy = false

    func begin() -> Bool {
        defer { isBusy = true }
        return !isBusy
    }

    func end() { isBusy = false }
}

extension HomeServer {
    func runBackups() async {
        while !Task.isCancelled {
            if let (plan, shelf) = try? store.backupPlan(), let plan, shelf.isDue(plan, now: Date()) { try? await keepBackup() }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func keepBackup() async throws {
        guard await backups.begin() else { throw HomeError.busy("A backup is already being made. Wait for it to finish.") }
        do {
            try store.keepBackup()
        } catch {
            await backups.end()
            throw error
        }
        await backups.end()
    }

    struct PlanView: Encodable {
        struct Kept: Encodable {
            let name: String
            let made: Date
            let size: Int
        }

        let folder: String
        let every: BackupPlan.Every
        let keep: Int
        /// True when one failing disk would take both the home and its backups.
        let sameDisk: Bool
        /// Newest first.
        let kept: [Kept]
        let problem: String?
    }

    func planView() throws -> PlanView? {
        let (plan, shelf) = try store.backupPlan()
        guard let plan else { return nil }
        func disk(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path)[.systemNumber] as? NSNumber)?.intValue }
        let here = disk(folder.path)
        return PlanView(folder: plan.folder, every: plan.every, keep: plan.keep, sameDisk: here != nil && here == disk(plan.folder),
                        kept: shelf.kept.reversed().map { .init(name: $0.name, made: $0.made, size: $0.size) }, problem: shelf.problem)
    }

    func addBackupPlan(to router: Router<BasicRequestContext>) {
        struct Answer: Encodable {
            let plan: PlanView?
        }
        router.get("/api/backup/plan") { request, _ in
            _ = try self.owner(request)
            return try Self.json(Answer(plan: try self.planView()))
        }

        struct Form: Decodable {
            let folder: String
            let every: BackupPlan.Every
            let keep: Int
        }
        router.put("/api/backup/plan") { request, _ in
            _ = try self.owner(request)
            let form = try await Self.body(Form.self, request)
            let owner = try self.owner(request)
            let plan = try BackupPlan.checked(folder: form.folder, every: form.every, keep: form.keep, home: self.folder)
            try self.store.setBackupPlan(plan, by: owner.id)
            return try Self.json(Answer(plan: try self.planView()))
        }
        router.delete("/api/backup/plan") { request, _ in
            try self.store.setBackupPlan(nil, by: try self.owner(request).id)
            return Response(status: .noContent)
        }
        // Tries the plan at once, so the owner needn't wait a day to learn that it works.
        router.post("/api/backup/plan/run") { request, _ in
            _ = try self.owner(request)
            try await self.keepBackup()
            _ = try self.owner(request)
            return try Self.json(Answer(plan: try self.planView()))
        }
    }
}

/// Fails when there is a file already. Outside the type, whose own `open` would hide the system's.
private func createFile(_ file: URL) throws -> FileHandle {
    let output = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard output >= 0 else { throw HomeError.storage }
    return FileHandle(fileDescriptor: output, closeOnDealloc: true)
}
