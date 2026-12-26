import ChatCore
import Foundation

/// One question that Home asks by itself at set times. What it may use is fixed when it is made: the words, the files,
/// the provider and the model. To change any of them, a person makes another one.
struct PromptTask: Equatable {
    let id: UUID
    let name: String
    let prompt: String
    let choice: ModelChoice
    /// The provider's name when the task was made, for the list.
    let provider: String
    let files: [UUID]
    let timing: Recurrence
    let budget: TaskBudget
    let first: Date
    let processed: Date?
    let state: DigestSchedule.State

    func next(now: Date) -> Date? {
        guard state == .active else { return nil }
        switch timing.standing(first: first, processed: processed, now: now) {
        case .due(let date), .waiting(let date): return date
        case .missed: return timing.next(after: now)
        case .over: return nil
        }
    }
}

struct PromptRun: Equatable {
    let id: Int
    /// Nil when the task was removed.
    let task: UUID?
    let name: String
    let due: Date
    let started: Date
    /// The chat that holds the question and its answer. Nil when nothing was sent, or when that isn't known.
    let chat: UUID?
    /// Why there is no answer. Empty while it is being sent.
    let problem: String

    var isUncertain: Bool { problem == HomeStore.uncertain }
}

/// Tasks and their runs. A slot is used up before anything is sent, so a crash can lose a run but never repeat one.
extension HomeStore {
    static let promptLimit = 32_000
    private static let taskCount = 20
    private static let taskRunCount = 100
    private static let goneTask = HomeError.missing("This task has been removed.")
    static let uncertain = "Home stopped while this was being sent. The provider may have received it and may charge for it, so it wasn’t sent again."
    private static let taskColumns = "id, name, prompt, provider_id, provider, model, files, timing, first, processed IS NOT NULL, processed, state, budget"

    private static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
    private static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
    private static func text(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    private static func task(_ row: CipherDatabase.Row) throws -> PromptTask {
        guard let state = DigestSchedule.State(rawValue: row.text(11)) else { throw HomeError.storage }
        return PromptTask(id: try row.uuid(0), name: row.text(1), prompt: row.text(2),
                          choice: ModelChoice(provider: try row.uuid(3), model: row.text(5)), provider: row.text(4),
                          files: try JSONDecoder().decode([UUID].self, from: row.data(6)),
                          timing: try JSONDecoder().decode(Recurrence.self, from: row.data(7)),
                          budget: try JSONDecoder().decode(TaskBudget.self, from: row.data(12)),
                          first: date(row.int(8)), processed: row.int(9) == 1 ? date(row.int(10)) : nil, state: state)
    }

    func tasks(of person: UUID) throws -> [PromptTask] { try db.locked { try savedTasks(of: person) } }

    /// Call it inside `locked`.
    private func savedTasks(of person: UUID) throws -> [PromptTask] {
        try db.rows("SELECT \(Self.taskColumns) FROM task WHERE account_id = ? ORDER BY rowid", [.text(person.uuidString)], read: Self.task)
    }

    /// Call it inside `locked`.
    func ownTask(_ id: UUID, of person: UUID) throws -> PromptTask {
        guard let task = try savedTasks(of: person).first(where: { $0.id == id }) else { throw Self.goneTask }
        return task
    }

    func addTask(_ name: String, prompt: String, provider: Provider, model: String, files: [UUID], timing: Recurrence, budget: TaskBudget,
                 for person: UUID, now: Date = Date()) throws {
        let first = try Self.start(timing.next, now: now)
        try db.locked {
            try db.transaction {
                guard try active(person).role.canChat else { throw HomeError.childChat }
                guard try savedTasks(of: person).count < Self.taskCount else { throw HomeError.busy("Remove a task you no longer need first.") }
                try db.execute("""
                INSERT INTO task(id, account_id, name, prompt, provider_id, provider, model, files, timing, budget, first, processed, state)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, 'active')
                """, [.text(UUID().uuidString), .text(person.uuidString), .text(name), .text(prompt), .text(provider.id.uuidString), .text(provider.name),
                      .text(model), .text(try Self.text(files)), .text(try Self.text(timing)), .text(try Self.text(budget)), .int(Self.seconds(first))])
            }
        }
    }

    /// Starting again begins with the next slot from now, and never with one that already ran.
    func setTask(_ id: UUID, active: Bool, of person: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                let task = try ownTask(id, of: person)
                if active {
                    guard task.state != .active else { return }
                    try db.execute("UPDATE task SET state = 'active', processed = NULL, first = ? WHERE id = ?",
                                   [.int(Self.seconds(try Self.start(task.timing.next, after: task.processed, now: now))), .text(id.uuidString)])
                } else {
                    try db.execute("UPDATE task SET state = 'stopped' WHERE id = ? AND state IN ('active', 'paused')", [.text(id.uuidString)])
                }
            }
        }
    }

    /// Its answers stay in the person's chats.
    func deleteTask(_ id: UUID, of person: UUID) throws {
        try db.locked {
            try db.execute("DELETE FROM task WHERE id = ? AND account_id = ?", [.text(id.uuidString), .text(person.uuidString)])
            guard db.changes == 1 else { throw Self.goneTask }
        }
    }

    // MARK: Runs

    func taskRuns(of person: UUID) throws -> [PromptRun] {
        try db.locked {
            try db.rows("SELECT id, name, due, started, chat, problem, coalesce(task_id, '') FROM task_run WHERE account_id = ? ORDER BY id DESC", [.text(person.uuidString)]) {
                PromptRun(id: $0.int(0), task: UUID(uuidString: $0.text(6)), name: $0.text(1), due: Self.date($0.int(2)), started: Self.date($0.int(3)),
                          chat: UUID(uuidString: $0.text(4)), problem: $0.text(5))
            }
        }
    }

    /// Tasks with a slot that is due, and who they belong to. Slots that are too long ago get one entry together, so a
    /// person can see that they were missed.
    func dueTasks(now: Date) throws -> [(task: PromptTask, person: UUID, due: Date)] {
        try db.locked {
            let waiting = try db.rows("""
            SELECT \(Self.taskColumns), account_id FROM task WHERE state = 'active'
                AND account_id IN (SELECT id FROM account WHERE status = 'active' AND role != 'child')
            """) { (try Self.task($0), try $0.uuid(13)) }
            return try waiting.compactMap { task, person in
                switch task.timing.standing(first: task.first, processed: task.processed, now: now) {
                case .due(let due): return (task, person, due)
                case .waiting: return nil
                case .over: _ = try move(task, to: .missed)
                case .missed(let slot, let count): try miss(task, for: person, slot, count: count, now: now)
                }
                return nil
            }
        }
    }

    /// Changes nothing if the task was stopped, started again or run since it was read. Call it inside `locked`.
    private func move(_ task: PromptTask, to state: DigestSchedule.State, processed: Date? = nil) throws -> Bool {
        let last = (processed ?? task.processed).map { CipherDatabase.Value.int(Self.seconds($0)) }
        try db.execute("""
        UPDATE task SET processed = \(last == nil ? "NULL" : "?"), state = ?
        WHERE id = ? AND state = 'active' AND first = ? AND coalesce(processed, -1) = ?
        """, (last.map { [$0] } ?? []) + [.text(state.rawValue), .text(task.id.uuidString), .int(Self.seconds(task.first)),
                                          .int(task.processed.map(Self.seconds) ?? -1)])
        return db.changes == 1
    }

    /// Call it inside `locked`.
    private func miss(_ task: PromptTask, for person: UUID, _ slot: Date, count: Int, now: Date) throws {
        try db.transaction {
            guard try move(task, to: task.timing.repeats ? .active : .missed, processed: slot) else { return }
            let which = count == 1 ? "This run was" : count < Recurrence.countLimit ? "\(count) runs up to this one were" : "Many runs up to this one were"
            _ = try insertRun(of: task, for: person, due: slot, now: now,
                              problem: which + " missed. Home was off or asleep, or your access was off. Nothing was sent.")
        }
    }

    /// Call it inside a transaction.
    private func insertRun(of task: PromptTask, for person: UUID, due: Date, now: Date, problem: String) throws -> Int {
        try db.execute("INSERT INTO task_run(account_id, task_id, name, due, started, chat, problem) VALUES (?, ?, ?, ?, ?, '', ?)",
                       [.text(person.uuidString), .text(task.id.uuidString), .text(task.name), .int(Self.seconds(due)), .int(Self.seconds(now)), .text(problem)])
        let run = try db.rows("SELECT last_insert_rowid()") { $0.int(0) }[0]
        try db.execute("""
        DELETE FROM task_run WHERE account_id = ? AND id NOT IN (SELECT id FROM task_run WHERE account_id = ? ORDER BY id DESC LIMIT \(Self.taskRunCount))
        """, [.text(person.uuidString), .text(person.uuidString)])
        return run
    }

    /// Uses up the slot. Returns nil when it is no longer there to use. Only the one who gets a number may send.
    func claim(_ task: PromptTask, for person: UUID, due: Date, now: Date) throws -> Int? {
        try db.locked {
            try db.transaction {
                guard let account = try? active(person), account.role.canChat,
                      try move(task, to: task.timing.repeats ? .active : .done, processed: due) else { return nil }
                return try insertRun(of: task, for: person, due: due, now: now, problem: "")
            }
        }
    }

    /// Asked last, just before a run is sent.
    func checkStillWanted(_ task: PromptTask, for person: UUID) throws {
        try db.locked {
            guard try active(person).role.canChat else { throw HomeError.childChat }
            guard let now = try savedTasks(of: person).first(where: { $0.id == task.id }), [.active, .done].contains(now.state) else {
                throw HomeError.busy("The task was stopped before this run was sent.")
            }
        }
    }

    func taskSent(_ run: Int, chat: UUID) throws {
        try db.locked { try db.execute("UPDATE task_run SET chat = ? WHERE id = ?", [.text(chat.uuidString), .int(run)]) }
    }

    /// Nothing was sent. `stops` is for a reason that someone has to settle first, so the task doesn't fail again and again.
    func taskBlocked(_ run: Int, of task: PromptTask, _ problem: String, stops: Bool) throws {
        try db.locked {
            try db.transaction {
                try db.execute("UPDATE task_run SET problem = ? WHERE id = ?", [.text(problem), .int(run)])
                if stops { try db.execute("UPDATE task SET state = 'failed' WHERE id = ? AND state IN ('active', 'done')", [.text(task.id.uuidString)]) }
            }
        }
    }

    /// Gives a slot back when nothing was sent and it can still run soon.
    func release(_ run: Int, of task: PromptTask, due: Date) throws {
        try db.locked {
            try db.transaction {
                try db.execute("DELETE FROM task_run WHERE id = ?", [.int(run)])
                try db.execute("""
                UPDATE task SET processed = \(task.processed == nil ? "NULL" : "?"), state = 'active'
                WHERE id = ? AND state IN ('active', 'done') AND first = ? AND processed = ?
                """, (task.processed.map { [.int(Self.seconds($0))] } ?? []) + [.text(task.id.uuidString), .int(Self.seconds(task.first)), .int(Self.seconds(due))])
            }
        }
    }

    /// Runs that were being sent when Home stopped. Call it once, before the first run.
    func endInterruptedTaskRuns() throws {
        try db.locked { try db.execute("UPDATE task_run SET problem = ? WHERE chat = '' AND problem = ''", [.text(Self.uncertain)]) }
    }
}
