import ChatCore
import Foundation

/// A saved choice of texts to look through.
struct Digest: Equatable {
    let id: UUID
    let name: String
    let files: [UUID]
}

struct DigestSchedule: Equatable {
    enum State: String, Encodable {
        /// Paused after moving to another Mac, stopped by its owner, or ended by itself.
        case active, paused, stopped, done, missed, failed
    }

    let id: UUID
    let digest: UUID
    let timing: ScheduleTiming
    let first: Date
    let processed: Date?
    let state: State

    func next(now: Date) -> Date? {
        state == .active ? timing.pending(first: first, after: processed, now: now, grace: HomeStore.grace) : nil
    }
}

struct DigestRun: Equatable {
    let id: Int
    let name: String
    /// When it was due, which is earlier than `finished` after the Mac slept.
    let due: Date
    /// The time zone of its schedule. Nil when someone ran it by hand, or when the schedule was removed.
    let zone: String?
    let finished: Date
    let scheduled: Bool
    /// Places in the texts, never their words, so a removed file leaves nothing behind.
    let citations: [KnowledgeMatch]
    let problem: String
}

/// Digests, their schedules and results. They read the person's files on this Mac and send nothing.
extension HomeStore {
    /// How late a run may still catch up. Slots older than this are skipped.
    static let grace: TimeInterval = 3600
    static let digestCount = 50
    static let scheduleCount = 20
    static let runCount = 100
    private static let gone = HomeError.missing("This digest or schedule has been removed.")

    private static func text(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    // MARK: Digests

    func digests(of person: UUID) throws -> [Digest] { try db.locked { try savedDigests(of: person) } }

    /// Call it inside `locked`.
    private func savedDigests(of person: UUID) throws -> [Digest] {
        try db.rows("SELECT id, name, files FROM digest WHERE account_id = ? ORDER BY rowid", [.text(person.uuidString)]) {
            Digest(id: try $0.uuid(0), name: $0.text(1), files: try JSONDecoder().decode([UUID].self, from: $0.data(2)))
        }
    }

    /// Call it inside `locked`.
    private func digest(_ id: UUID, of person: UUID) throws -> Digest {
        guard let digest = try savedDigests(of: person).first(where: { $0.id == id }) else { throw Self.gone }
        return digest
    }

    func addDigest(_ name: String, files: [UUID], for person: UUID) throws {
        try db.locked {
            try db.transaction {
                guard try savedDigests(of: person).count < Self.digestCount else { throw HomeError.busy("Remove a digest you no longer need first.") }
                try db.execute("INSERT INTO digest VALUES (?, ?, ?, ?)",
                               [.text(UUID().uuidString), .text(person.uuidString), .text(name), .text(try Self.text(files))])
            }
        }
    }

    /// Its schedules stay and use the new choice from their next run. Earlier results keep the name they ran under.
    /// A schedule fails only when a file was removed, and the new choice settles that, so it goes on from its next slot.
    /// One that was to run once has no slot left and stays as it is.
    func changeDigest(_ id: UUID, name: String, files: [UUID], of person: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                try db.execute("UPDATE digest SET name = ?, files = ? WHERE id = ? AND account_id = ?",
                               [.text(name), .text(try Self.text(files)), .text(id.uuidString), .text(person.uuidString)])
                guard db.changes == 1 else { throw Self.gone }
                for schedule in try savedSchedules(of: person) where schedule.digest == id && schedule.state == .failed {
                    guard let first = schedule.timing.next(after: now) else { continue }
                    try restart(schedule.id, from: first)
                }
            }
        }
    }

    /// Call it inside a transaction.
    private func restart(_ schedule: UUID, from first: Date) throws {
        try db.execute("UPDATE schedule SET state = 'active', processed = NULL, first = ? WHERE id = ?",
                       [.int(Self.seconds(first)), .text(schedule.uuidString)])
    }

    func deleteDigest(_ id: UUID, of person: UUID) throws {
        try db.locked {
            try db.execute("DELETE FROM digest WHERE id = ? AND account_id = ?", [.text(id.uuidString), .text(person.uuidString)])
            guard db.changes == 1 else { throw Self.gone }
        }
    }

    // MARK: Schedules

    private static let scheduleColumns = "s.id, s.digest_id, s.timing, s.first, s.processed IS NOT NULL, s.processed, s.state"

    private static func schedule(_ row: CipherDatabase.Row) throws -> DigestSchedule {
        guard let state = DigestSchedule.State(rawValue: row.text(6)) else { throw HomeError.storage }
        return DigestSchedule(id: try row.uuid(0), digest: try row.uuid(1),
                              timing: try JSONDecoder().decode(ScheduleTiming.self, from: row.data(2)),
                              first: date(row.int(3)), processed: row.int(4) == 1 ? date(row.int(5)) : nil, state: state)
    }

    func schedules(of person: UUID) throws -> [DigestSchedule] { try db.locked { try savedSchedules(of: person) } }

    /// Call it inside `locked`.
    private func savedSchedules(of person: UUID) throws -> [DigestSchedule] {
        try db.rows("SELECT \(Self.scheduleColumns) FROM schedule s JOIN digest d ON d.id = s.digest_id WHERE d.account_id = ? ORDER BY s.rowid",
                    [.text(person.uuidString)], read: Self.schedule)
    }

    /// The first slot of a schedule that starts now. `processed` is the last one that ran before it was stopped.
    static func start(_ next: (Date) -> Date?, after processed: Date? = nil, now: Date) throws -> Date {
        // After the clock went back, the next slot can be one that already ran. A slot further ahead than
        // a day comes from a clock that was wrong, and must not hold the schedule up until then.
        let ran = processed.flatMap { $0 < now.addingTimeInterval(86_400) ? $0 : nil }
        guard let first = next(max(now, ran ?? now)) else { throw HomeError.invalid("Choose a time in the future.") }
        return first
    }

    func addSchedule(_ timing: ScheduleTiming, for digest: UUID, of person: UUID, now: Date = Date()) throws {
        let first = try Self.start(timing.next, now: now)
        try db.locked {
            try db.transaction {
                _ = try self.digest(digest, of: person)
                guard try savedSchedules(of: person).count < Self.scheduleCount else {
                    throw HomeError.busy("Remove a schedule you no longer need first.")
                }
                try db.execute("INSERT INTO schedule VALUES (?, ?, ?, ?, NULL, 'active')",
                               [.text(UUID().uuidString), .text(digest.uuidString), .text(try Self.text(timing)), .int(Self.seconds(first))])
            }
        }
    }

    /// Stopping keeps the schedule in the list. Starting it again begins with the next slot from now.
    func setSchedule(_ id: UUID, active: Bool, of person: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                guard let schedule = try savedSchedules(of: person).first(where: { $0.id == id }) else { throw Self.gone }
                if active {
                    guard schedule.state != .active else { return }
                    guard try !awaitingHandoff(of: person).contains(id) else {
                        throw HomeError.busy("localGPT.app may still run this schedule, so it stays paused here until the move is finished.")
                    }
                    try restart(id, from: try Self.start(schedule.timing.next, after: schedule.processed, now: now))
                } else {
                    try db.execute("UPDATE schedule SET state = 'stopped' WHERE id = ? AND state IN ('active', 'paused')", [.text(id.uuidString)])
                }
            }
        }
    }

    func deleteSchedule(_ id: UUID, of person: UUID) throws {
        try db.locked {
            guard try savedSchedules(of: person).contains(where: { $0.id == id }) else { throw Self.gone }
            try db.execute("DELETE FROM schedule WHERE id = ?", [.text(id.uuidString)])
        }
    }

    // MARK: Runs

    func runs(of person: UUID) throws -> [DigestRun] {
        try db.locked {
            try db.rows("""
            SELECT r.id, r.name, r.due, r.finished, r.schedule_id IS NOT NULL, r.citations, r.problem, s.timing
            FROM run r LEFT JOIN schedule s ON s.id = r.schedule_id WHERE r.account_id = ? ORDER BY r.id DESC
            """, [.text(person.uuidString)]) {
                DigestRun(id: $0.int(0), name: $0.text(1), due: Self.date($0.int(2)),
                          zone: $0.data(7).isEmpty ? nil : try JSONDecoder().decode(ScheduleTiming.self, from: $0.data(7)).zoneID, finished: Self.date($0.int(3)), scheduled: $0.int(4) == 1,
                          citations: try JSONDecoder().decode([KnowledgeMatch].self, from: $0.data(5)), problem: $0.text(6))
            }
        }
    }

    func deleteRun(_ id: Int, of person: UUID) throws {
        try db.locked { try db.execute("DELETE FROM run WHERE id = ? AND account_id = ?", [.int(id), .text(person.uuidString)]) }
    }

    /// Looks through the texts as they are now. `reading` is called once the first has been read.
    private func read(_ digest: Digest, for person: UUID, reading: () throws -> Void = {}) throws -> (citations: [KnowledgeMatch], problem: String) {
        let libraries = [try library(of: person), try library(of: nil)]
        var notes: [KnowledgeSource] = []
        for id in digest.files {
            guard let (library, entry) = try libraries.lazy.compactMap({ library in
                try library.entries().first { $0.id == id && Self.canDigest($0) }.map { (library, $0) }
            }).first else { return ([], "A file this digest covers was removed. Edit the digest to leave it out.") }
            notes.append(KnowledgeSource(id: id, kind: .note, title: entry.title,
                                         text: String(decoding: try library.original(of: id), as: UTF8.self), fingerprint: entry.fingerprint, length: entry.length))
            if notes.count == 1 { try reading() }
        }
        // Reading takes time, and a text can be removed meanwhile. Then there is no result to save, and the next round
        // says what is missing.
        let left = try libraries.flatMap { try $0.entries() }
        guard notes.allSatisfy({ note in left.contains { $0.id == note.id && $0.fingerprint == note.fingerprint } }) else {
            throw HomeError.busy("A file changed while it was being read. Try again.")
        }
        return (DigestContent.citations(from: notes, scope: Set(digest.files)), "")
    }

    static func canDigest(_ entry: LibraryEntry) -> Bool { entry.kind == "note" || entry.kind == "text" }

    /// Call it inside a transaction.
    private func save(_ digest: Digest, for person: UUID, schedule: UUID?, due: Date, now: Date,
                      _ result: (citations: [KnowledgeMatch], problem: String)) throws {
        try db.execute("""
        INSERT INTO run(account_id, schedule_id, name, due, finished, files, citations, problem)
        VALUES (?, \(schedule == nil ? "NULL" : "?"), ?, ?, ?, ?, ?, ?)
        """, [.text(person.uuidString)] + (schedule.map { [.text($0.uuidString)] } ?? [])
            + [.text(digest.name), .int(Self.seconds(due)), .int(Self.seconds(now)), .text(try Self.text(digest.files)),
               .text(try Self.text(result.citations)), .text(result.problem)])
        try db.execute("""
        DELETE FROM run WHERE account_id = ? AND id NOT IN (SELECT id FROM run WHERE account_id = ? ORDER BY id DESC LIMIT \(Self.runCount))
        """, [.text(person.uuidString), .text(person.uuidString)])
    }

    func runNow(_ id: UUID, for person: UUID, now: Date = Date(), reading: () throws -> Void = {}) throws {
        let digest = try db.locked { try self.digest(id, of: person) }
        let result = try read(digest, for: person, reading: reading)
        try db.locked {
            try db.transaction {
                try checkStillAllowed(digest, for: person)
                try save(digest, for: person, schedule: nil, due: now, now: now, result)
            }
        }
    }

    /// Reading takes time. Nothing is saved if the person's access ended or the digest was changed or removed
    /// meanwhile. Call it inside the transaction that saves the result.
    private func checkStillAllowed(_ digest: Digest, for person: UUID) throws {
        guard try active(person).role.canChat else { throw HomeError.childChat }
        guard try self.digest(digest.id, of: person) == digest else { throw HomeError.busy("The digest was changed while it ran. Run it again.") }
    }

    /// The ones that can run, with their people. Call it inside `locked`.
    private func waitingSchedules() throws -> [(DigestSchedule, UUID)] {
        try db.rows("""
        SELECT \(Self.scheduleColumns), d.account_id FROM schedule s JOIN digest d ON d.id = s.digest_id
        JOIN account a ON a.id = d.account_id WHERE s.state = 'active' AND a.status = 'active' AND a.role != 'child'
        """) { (try Self.schedule($0), try $0.uuid(7)) }
    }

    /// Call it inside `locked`.
    func activeSchedules() throws -> [DigestSchedule] { try waitingSchedules().map(\.0) }

    /// Runs what is due. The result and the schedule's place are saved in one step, so stopping the server at any
    /// point leaves a run either finished once or still to do. `reading` lets tests act while a text is being read.
    func runDue(now: Date = Date(), reading: () throws -> Void = {}) throws {
        let waiting = try db.locked { try waitingSchedules() }
        for (schedule, person) in waiting {
            guard let due = schedule.next(now: now) else {
                // Only a single run can have nothing left. It passed while Home was off.
                try db.locked { try move(schedule, to: .missed) }
                continue
            }
            // One person's trouble must not hold up the others. It is tried again on the next round.
            if due <= now { try? run(schedule, for: person, due: due, now: now, reading) }
        }
    }

    /// Changes nothing if the schedule was stopped, started again or run since it was read. Call it inside `locked`.
    @discardableResult
    private func move(_ schedule: DigestSchedule, to state: DigestSchedule.State, processed: Date? = nil) throws -> Bool {
        let last = (processed ?? schedule.processed).map { CipherDatabase.Value.int(Self.seconds($0)) }
        try db.execute("""
        UPDATE schedule SET processed = \(last == nil ? "NULL" : "?"), state = ?
        WHERE id = ? AND state = 'active' AND first = ? AND coalesce(processed, -1) = ?
        """, (last.map { [$0] } ?? []) + [.text(state.rawValue), .text(schedule.id.uuidString), .int(Self.seconds(schedule.first)),
                                          .int(schedule.processed.map(Self.seconds) ?? -1)])
        return db.changes == 1
    }

    private func run(_ schedule: DigestSchedule, for person: UUID, due: Date, now: Date, _ reading: () throws -> Void) throws {
        let digest = try db.locked { try self.digest(schedule.digest, of: person) }
        let result = try read(digest, for: person, reading: reading)
        let state: DigestSchedule.State = !result.problem.isEmpty ? .failed : schedule.timing.repeats ? .active : .done
        try db.locked {
            try db.transaction {
                // Nothing is saved if it was stopped or already run meanwhile.
                guard try move(schedule, to: state, processed: due) else { return }
                // Throwing leaves the slot to do. The next round runs an edited digest as it is now, and skips a person without access.
                try checkStillAllowed(digest, for: person)
                try save(digest, for: person, schedule: schedule.id, due: due, now: now, result)
            }
        }
    }
}
