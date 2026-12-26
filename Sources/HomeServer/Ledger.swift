import ChatCore
import Foundation

/// How much someone has used in a month. It never says what they asked.
struct Usage: Codable, Equatable {
    var messages = 0
    var input = 0
    var output = 0

    var total: Int { input + output }

    static func + (left: Usage, right: Usage) -> Usage {
        Usage(messages: left.messages + right.messages, input: left.input + right.input, output: left.output + right.output)
    }
}

struct ModelUsage: Encodable, Equatable {
    let provider: String
    let model: String
    let usage: Usage
}

/// Something worth looking back on, kept for a year. It holds names and settings, never messages, keys or links.
struct HomeEvent: Encodable, Equatable {
    enum Kind: String, Encodable {
        case setUp, signedIn, invited, linkMade, invitationCancelled, joined, passwordReplaced, passwordChanged
        case accessOff, accessOn, roleChanged, limitChanged, recoveryCodeMade, tookOver
        case backupCodeShown, backupMade, restored
        case providerAdded, providerRemoved, providerRenamed, keyReplaced, modelOn, modelOff, modelTested, instructionsChanged
        case sharedAdded, sharedChanged, sharedRemoved
        case devicesOn, devicesOff, deviceAdded, deviceRemoved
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
    /// Checks access and the limit, then books the message at an estimated size. Nothing is sent if it throws.
    let reserve: @Sendable (_ bytes: Int) throws -> Int
    /// Replaces the estimate once the reply has ended.
    let settle: @Sendable (_ entry: Int, _ outcome: Outcome) -> Void

    enum Outcome: Equatable {
        /// The provider turned the request down or was never reached, so it can't have charged for it.
        case notServed
        /// Counts the provider reported, and the size of the text that arrived.
        case served(TokenUsage, bytes: Int, complete: Bool)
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

    /// The check and the booking are one transaction, so messages sent at the same moment can't both use the last of a limit.
    func reserve(for person: UUID, provider: Provider, model: String, bytes: Int, now: Date = Date()) throws -> Int {
        try db.locked {
            try db.transaction {
                let estimate = Self.tokens(inBytes: bytes)
                if let limit = try limit(of: person), try used(by: person, now: now).total + estimate > limit {
                    throw HomeError.monthlyLimit
                }
                try db.execute("DELETE FROM usage WHERE at < ?", [.int(Int(now.timeIntervalSince1970) - 400 * 86_400)])
                try db.execute("""
                INSERT INTO usage(account_id, at, provider, model, input, output) VALUES (?, ?, ?, ?, ?, 0)
                """, [.text(person.uuidString), .int(Int(now.timeIntervalSince1970)), .text(provider.name), .text(model), .int(estimate)])
                return try db.rows("SELECT last_insert_rowid()") { $0.int(0) }[0]
            }
        }
    }

    func settle(_ entry: Int, _ outcome: ReplyBill.Outcome) throws {
        try db.locked {
            switch outcome {
            case .notServed:
                try db.execute("DELETE FROM usage WHERE id = ?", [.int(entry)])
            case .served(let counts, let bytes, let complete):
                // Without a final count, the estimate for the question stands and the reply is estimated from its text.
                let output = complete && counts.output > 0 ? counts.output : max(counts.output, Self.tokens(inBytes: bytes))
                try db.execute("UPDATE usage SET input = CASE WHEN ? > 0 THEN ? ELSE input END, output = ? WHERE id = ?",
                               [.int(counts.input), .int(counts.input), .int(output), .int(entry)])
            }
        }
    }

    private func used(by person: UUID, now: Date) throws -> Usage {
        try db.rows("SELECT count(*), coalesce(sum(input), 0), coalesce(sum(output), 0) FROM usage WHERE account_id = ? AND at >= ?",
                    [.text(person.uuidString), .int(Int(Self.month(of: now).timeIntervalSince1970))]) {
            Usage(messages: $0.int(0), input: $0.int(1), output: $0.int(2))
        }.first ?? Usage()
    }

    private func limit(of person: UUID) throws -> Int? {
        try db.rows("SELECT tokens FROM allowance WHERE account_id = ?", [.text(person.uuidString)]) { $0.int(0) }.first
    }

    func usage(of person: UUID, now: Date = Date()) throws -> (used: Usage, limit: Int?, models: [ModelUsage]) {
        try db.locked {
            let models = try db.rows("""
            SELECT provider, model, count(*), sum(input), sum(output) FROM usage WHERE account_id = ? AND at >= ?
            GROUP BY provider, model ORDER BY sum(input) + sum(output) DESC
            """, [.text(person.uuidString), .int(Int(Self.month(of: now).timeIntervalSince1970))]) {
                ModelUsage(provider: $0.text(0), model: $0.text(1), usage: Usage(messages: $0.int(2), input: $0.int(3), output: $0.int(4)))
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
