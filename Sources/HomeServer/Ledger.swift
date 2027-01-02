import ChatCore
import Foundation

/// How much someone has used in a month. It never says what they asked.
struct Usage: Codable, Equatable {
    var messages = 0
    var input = 0
    var output = 0
    /// What replies may have used on top of `output`: those still arriving, and those that broke off before the
    /// provider said how much they used. It counts toward a limit, because the provider may charge for it.
    var held = 0

    var total: Int { input + output + held }

    static func + (left: Usage, right: Usage) -> Usage {
        Usage(messages: left.messages + right.messages, input: left.input + right.input, output: left.output + right.output,
              held: left.held + right.held)
    }
}

struct ModelUsage: Encodable, Equatable {
    let provider: String
    let model: String
    let usage: Usage
    /// Nil when nobody entered a price, which is not the same as free.
    var rate: Rate?
    /// Nil without a price.
    var cost: Cost?
}

/// Something worth looking back on, kept for a year. It holds names and settings, never messages, keys or links.
struct HomeEvent: Encodable, Equatable {
    enum Kind: String, Encodable {
        case setUp, signedIn, invited, linkMade, invitationCancelled, joined, passwordReplaced, passwordChanged
        case accessOff, accessOn, roleChanged, limitChanged, recoveryCodeMade, tookOver
        case featureOn, featureOff
        case connectionOn, connectionOff, connectionAdded, connectionRemoved
        case pluginInstalled, pluginOn, pluginOff, pluginRemoved
        case devicesOn, devicesOff, deviceAdded, deviceRemoved
        case backupCodeShown, backupMade, restored, backupKept, backupPlanChanged, backupPlanEnded
        case providerAdded, providerRemoved, providerRenamed, keyReplaced, modelOn, modelOff, modelTested, instructionsChanged, rateChanged, rateRemoved
        case sharedAdded, sharedChanged, sharedRemoved
        case childRulesChanged, childGuideChanged, childProviderOn, childProviderOff, childTimeGiven
    }

    let at: Date
    let actor: String
    let kind: Kind
    /// The person, provider or model it happened to.
    let subject: String
    let detail: String
}

/// Ties one reply to the ledger. The reply center calls it and knows nothing else about limits.
struct ReplyBill: Sendable {
    /// Checks access and the limit, then books the question at an estimated size and the longest reply it may get.
    /// Nothing is sent if it throws. `output` is the longest reply the model would be asked for, in tokens.
    let reserve: @Sendable (_ bytes: Int, _ output: Int) throws -> Booking
    /// Replaces the estimate once the reply has ended.
    let settle: @Sendable (_ entry: Int, _ outcome: Outcome) -> Void
    /// Asked once more when everything is saved and the request is about to leave. A reason means it isn't sent.
    var refusal: @Sendable () -> String? = { nil }

    struct Booking: Equatable {
        let entry: Int
        /// The longest reply to ask the provider for. Less than was wanted when the month's limit has less left.
        let output: Int
    }

    enum Ending: Equatable {
        case complete
        /// The provider stopped it at the length that was asked for.
        case atLimit
        /// It was stopped or broke off, so there was no final count.
        case brokenOff
    }

    enum Outcome: Equatable {
        /// The provider turned the request down or was never reached, so it can't have charged for it.
        case notServed
        /// Counts the provider reported, and the size of the text that arrived.
        case served(TokenUsage, bytes: Int, Ending)
    }
}

extension HomeStore {
    /// Providers count in tokens and report them only at the end. Until then, three bytes count as one token,
    /// which is a little high for most languages.
    static func tokens(inBytes bytes: Int) -> Int { (bytes + 2) / 3 }

    /// Months follow the clock of the Mac the server runs on.
    static func month(of date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    // MARK: Usage and limits

    /// A shorter reply than this is rarely an answer, so the message isn't sent when a limit leaves less.
    static let shortestReply = 256

    /// Stands in the ledger where a task's ID would be, for the check of a child's question. It counts toward the month
    /// in tokens, and not as a message.
    static let checkMark = "check"

    /// The check and the booking are one transaction, so messages sent at the same moment can't use the same tokens.
    /// The longest reply is booked too, and the provider is asked not to write more than that. A task's own limit is
    /// checked in the same transaction, and the reply is as long as both limits allow.
    func reserve(for person: UUID, provider: Provider, model: String, bytes: Int, output: Int, task: PromptTask? = nil, checking: Bool = false,
                 now clock: @autoclosure () -> Date = Date()) throws -> ReplyBill.Booking {
        try db.locked {
            try db.transaction {
                // Read here, because waiting for the database can take us into the next month.
                let now = clock()
                try checkChild(person, ModelChoice(provider: provider.id, model: model), scheduled: task != nil, now: now)
                let estimate = Self.tokens(inBytes: bytes)
                var output = output
                if let limit = try limit(of: person) {
                    let left = limit - (try used(by: person, now: now).total) - estimate
                    guard left >= min(output, Self.shortestReply) else { throw HomeError.monthlyLimit }
                    output = min(output, left)
                }
                if let task {
                    guard let room = try task.budget.room(for: estimate, output: output, after: try used(byTask: task.id, of: person, now: now),
                                                          at: try savedRate(of: ModelChoice(provider: provider.id, model: model))) else { throw HomeError.taskLimit }
                    output = room
                }
                try db.execute("DELETE FROM usage WHERE at < ?", [.int(Int(now.timeIntervalSince1970) - 400 * 86_400)])
                try db.execute("""
                INSERT INTO usage(account_id, at, provider, model, input, output, held, provider_id, task_id) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?)
                """, [.text(person.uuidString), .int(Int(now.timeIntervalSince1970)), .text(provider.name), .text(model), .int(estimate), .int(output),
                      .text(provider.id.uuidString), .text(checking ? Self.checkMark : task?.id.uuidString ?? "")])
                return .init(entry: try db.rows("SELECT last_insert_rowid()") { $0.int(0) }[0], output: output)
            }
        }
    }

    func settle(_ entry: Int, _ outcome: ReplyBill.Outcome) throws {
        try db.locked {
            switch outcome {
            case .notServed:
                try db.execute("DELETE FROM usage WHERE id = ?", [.int(entry)])
            case .served(let counts, let bytes, let ending):
                // Without a count, the estimate for the question stands and the reply is estimated from its text.
                let isFinal = ending != .brokenOff && counts.output > 0
                let output = isFinal ? counts.output : max(counts.output, Self.tokens(inBytes: bytes))
                // What was booked for the reply is given back once its real length is known. A whole reply without a
                // count is known by its text, and one that was cut at the limit used all of it. One that broke off
                // may have used more than arrived, such as for thinking, so its booking stays.
                try db.execute("""
                UPDATE usage SET input = CASE WHEN ? > 0 THEN ? ELSE input END,
                    output = CASE WHEN ? THEN max(?, held) ELSE ? END, held = CASE WHEN ? THEN held ELSE 0 END WHERE id = ?
                """, [.int(counts.input), .int(counts.input), .int(ending == .atLimit && !isFinal ? 1 : 0), .int(output), .int(output),
                      .int(ending == .brokenOff ? 1 : 0), .int(entry)])
            }
        }
    }

    private func used(by person: UUID, now: Date) throws -> Usage {
        try db.rows("SELECT count(CASE WHEN task_id != '\(Self.checkMark)' THEN 1 END), coalesce(sum(input), 0), coalesce(sum(output), 0), coalesce(sum(max(held - output, 0)), 0) FROM usage WHERE account_id = ? AND at >= ?",
                    [.text(person.uuidString), .int(Int(Self.month(of: now).timeIntervalSince1970))]) {
            Usage(messages: $0.int(0), input: $0.int(1), output: $0.int(2), held: $0.int(3))
        }.first ?? Usage()
    }

    private func limit(of person: UUID) throws -> Int? {
        try db.rows("SELECT tokens FROM allowance WHERE account_id = ?", [.text(person.uuidString)]) { $0.int(0) }.first
    }

    func usage(of person: UUID, now: Date = Date()) throws -> (used: Usage, limit: Int?, models: [ModelUsage]) {
        try db.locked {
            let models = try db.rows("""
            SELECT u.provider, u.model, count(CASE WHEN u.task_id != '\(Self.checkMark)' THEN 1 END), sum(u.input), sum(u.output), sum(max(u.held - u.output, 0)),
                r.currency IS NOT NULL, coalesce(r.currency, ''), coalesce(r.input, ''), coalesce(r.output, ''), coalesce(r.source, '')
            FROM usage u LEFT JOIN rate r ON r.provider_id = u.provider_id AND r.model = u.model
            WHERE u.account_id = ? AND u.at >= ?
            GROUP BY u.provider, u.model, u.provider_id ORDER BY sum(u.input) + sum(u.output) DESC
            """, [.text(person.uuidString), .int(Int(Self.month(of: now).timeIntervalSince1970))]) {
                var found = ModelUsage(provider: $0.text(0), model: $0.text(1), usage: Usage(messages: $0.int(2), input: $0.int(3), output: $0.int(4), held: $0.int(5)),
                                       rate: $0.int(6) == 1 ? Self.rate($0, from: 7) : nil)
                found.cost = Cost.totals([found]).first
                return found
            }
            return (models.reduce(Usage()) { $0 + $1.usage }, try limit(of: person), models)
        }
    }

    /// Nil takes the limit away. The owner may also limit their own account.
    func setLimit(_ tokens: Int?, of id: UUID, by actor: UUID) throws {
        try db.locked {
            try db.transaction {
                let caller = try active(actor)
                let person = id == actor && caller.role == .owner ? caller : try managed(id, by: actor).0
                if let tokens {
                    try db.execute("INSERT INTO allowance VALUES (?, ?) ON CONFLICT(account_id) DO UPDATE SET tokens = excluded.tokens",
                                   [.text(id.uuidString), .int(tokens)])
                } else {
                    try db.execute("DELETE FROM allowance WHERE account_id = ?", [.text(id.uuidString)])
                }
                try note(.limitChanged, by: caller, person.name, tokens.map(String.init) ?? "")
            }
        }
    }

    // MARK: Activity

    /// Call it inside `locked`, and inside the transaction that makes the change where there is one.
    func note(_ kind: HomeEvent.Kind, by actor: Account, _ subject: String = "", _ detail: String = "", now: Date = Date()) throws {
        try db.execute("DELETE FROM event WHERE at < ?", [.int(Int(now.timeIntervalSince1970) - 366 * 86_400)])
        try db.execute("INSERT INTO event(at, actor, kind, subject, detail) VALUES (?, ?, ?, ?, ?)",
                       [.int(Int(now.timeIntervalSince1970)), .text(actor.name), .text(kind.rawValue), .text(subject), .text(detail)])
    }

    func record(_ kind: HomeEvent.Kind, by actor: Account, _ subject: String = "", _ detail: String = "") throws {
        try db.locked { try note(kind, by: actor, subject, detail) }
    }

    /// Newest first. Kinds from a later version are left out.
    func events(limit: Int = 200) throws -> [HomeEvent] {
        try db.locked {
            try db.rows("SELECT at, actor, kind, subject, detail FROM event ORDER BY id DESC LIMIT ?", [.int(limit)]) { row in
                HomeEvent.Kind(rawValue: row.text(2)).map {
                    HomeEvent(at: Date(timeIntervalSince1970: TimeInterval(row.int(0))), actor: row.text(1), kind: $0,
                              subject: row.text(3), detail: row.text(4))
                }
            }.compactMap { $0 }
        }
    }
}
