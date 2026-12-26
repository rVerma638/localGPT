import CryptoKit
import Foundation
import Hummingbird

/// A person's yes to one exact task, for a while. Tasks run while nobody watches, so without it nothing is sent.
struct TaskApproval: Equatable {
    static let days = 1...90

    /// Stands for everything that was approved. If any of it changes, this no longer matches.
    let scope: String
    let given: Date
    let expires: Date

    enum Standing: String, Encodable { case missing, given, expired, changed }

    static func standing(_ approval: TaskApproval?, scope: String?, now: Date) -> Standing {
        guard let approval else { return .missing }
        guard approval.scope == scope else { return .changed }
        // A clock that was set back doesn't bring an approval forward.
        return approval.given <= now.addingTimeInterval(300) && now < approval.expires ? .given : .expired
    }
}

/// What an approval covers. The name is left out, because it changes nothing about a run.
private struct TaskScope: Encodable {
    struct File: Encodable {
        let id: UUID
        /// Facts can be edited in place, and then they are something else to send.
        let content: String
    }

    var version = 1
    let task: UUID
    let person: UUID
    let prompt: String
    let provider: UUID
    let model: String
    let files: [File]
    let timing: Recurrence
    let budget: TaskBudget
}

extension HomeStore {
    func approval(of task: UUID) throws -> TaskApproval? {
        try db.locked {
            try db.rows("SELECT scope, given, expires FROM approval WHERE task_id = ?", [.text(task.uuidString)]) {
                TaskApproval(scope: $0.text(0), given: Date(timeIntervalSince1970: TimeInterval($0.int(1))), expires: Date(timeIntervalSince1970: TimeInterval($0.int(2))))
            }.first
        }
    }

    /// Nil takes it back. Works only for the person's own task.
    func setApproval(_ approval: TaskApproval?, of task: UUID, for person: UUID) throws {
        try db.locked {
            try db.transaction {
                guard try active(person).role.canChat else { throw HomeError.childChat }
                _ = try ownTask(task, of: person)
                try db.execute("DELETE FROM approval WHERE task_id = ?", [.text(task.uuidString)])
                guard let approval else { return }
                try db.execute("INSERT INTO approval(task_id, scope, given, expires) VALUES (?, ?, ?, ?)",
                               [.text(task.uuidString), .text(approval.scope), .int(Int(approval.given.timeIntervalSince1970)), .int(Int(approval.expires.timeIntervalSince1970))])
            }
        }
    }
}

extension HomeServer {
    /// Worked out again from what is saved now, every time. Fails when a file is gone.
    func scope(of task: PromptTask, for person: Account) throws -> String {
        let known = Dictionary(uniqueKeysWithValues: try files(task.files, for: person).map { ($0.entry.id, $0.entry.fingerprint) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(TaskScope(task: task.id, person: person.id, prompt: task.prompt, provider: task.choice.provider, model: task.choice.model,
                                                files: try task.files.map {
                                                    guard let content = known[$0] else { throw HomeError.missing("A file of this task is gone, so nothing was sent.") }
                                                    return .init(id: $0, content: content)
                                                }, timing: task.timing, budget: task.budget))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Asked right before sending, with the task as it is saved at that moment. `now` is read last, after everything that can take time.
    func checkApproval(of task: UUID, for person: UUID, now: @autoclosure () -> Date) throws {
        let (saved, account) = try store.db.locked { (try store.ownTask(task, of: person), try store.active(person)) }
        let scope = try scope(of: saved, for: account), approval = try store.approval(of: task)
        switch TaskApproval.standing(approval, scope: scope, now: now()) {
        case .given: return
        case .missing: throw HomeError.unapproved("This task isn’t approved, so nothing was sent. Review it and approve it to let it run.")
        case .expired: throw HomeError.unapproved("The approval for this task has ended, so nothing was sent. Review it and approve it again.")
        case .changed: throw HomeError.unapproved("This task or one of its files changed after it was approved, so nothing was sent. Review it and approve it again.")
        }
    }
}
