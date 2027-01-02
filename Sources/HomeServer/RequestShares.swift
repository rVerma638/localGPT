import ChatCore
import CryptoKit
import Foundation
import Hummingbird

/// Part of a request that its reporter chose to show one named adult (#176), and perhaps asked them to take it on.
/// Only the chosen fields are copied, as they were when the reporter agreed. The private note, the chat it came from and
/// the history never leave the reporter's file. Taking a request on moves no key, approval or spending with it.
struct RequestShare: Equatable {
    enum Answer: String, Codable {
        /// Only shown, nothing asked.
        case none
        case waiting, accepted, declined
    }

    /// What may be shared. Anything else stays with the reporter.
    enum Field: String, Codable, CaseIterable {
        case title, nextStep, checkAt

        var label: String {
            switch self {
            case .title: return "What it is"
            case .nextStep: return "Next step"
            case .checkAt: return "When to check"
            }
        }
    }

    struct Shown: Codable, Equatable {
        let field: Field
        let value: String
    }

    let id: UUID
    let request: UUID
    let sender: UUID
    let recipient: UUID
    let shown: [Shown]
    /// Whether the reporter asked the recipient to take it on.
    let handoff: Bool
    let answerBy: Date?
    var answer: Answer
    let version: Int
    let created: Date
    var answered: Date?
    var withdrawn: Date?

    /// Nobody answered in time, so it is still the sender's.
    func ranOut(now: Date) -> Bool { answer == .waiting && (answerBy.map { now > $0 } ?? false) }

    static let answerTime: TimeInterval = 3 * 24 * 60 * 60
    static let longestAnswerTime: TimeInterval = 30 * 24 * 60 * 60
}

/// What the reporter agrees to, worked out the same way for the preview and for the share, so any change shows.
struct SharePreview: Encodable, Equatable {
    struct Line: Encodable, Equatable {
        let field: RequestShare.Field
        let label: String
        let value: String
    }

    let recipient: UUID
    let recipientName: String
    let lines: [Line]
    let handoff: Bool
    let answerBy: Date?
    let version: Int
    let fingerprint: String

    init(_ request: HouseholdRequest, to recipient: Account, fields: [RequestShare.Field], handoff: Bool, answerBy: Date?) throws {
        let chosen = RequestShare.Field.allCases.filter(fields.contains)
        guard !chosen.isEmpty else { throw HomeError.invalid("Choose what to share.") }
        guard chosen.contains(.title) else { throw HomeError.invalid("Share at least what it is.") }
        let time = ISO8601DateFormatter()
        lines = try chosen.map { field in
            let value: String
            switch field {
            case .title: value = request.title
            case .nextStep: value = request.nextStep
            case .checkAt: value = request.checkAt.map(time.string(from:)) ?? ""
            }
            guard !value.isEmpty else { throw HomeError.invalid("“\(field.label)” is empty, so there is nothing to share.") }
            return Line(field: field, label: field.label, value: value)
        }
        self.recipient = recipient.id
        recipientName = recipient.name
        self.handoff = handoff
        self.answerBy = handoff ? answerBy : nil
        version = request.version
        // The request, its version, the person and their role, and every word that would be shown.
        let parts = [request.id.uuidString, String(version), recipient.id.uuidString, recipient.role.rawValue, handoff ? "take it on" : "only show",
                     self.answerBy.map { String(Int($0.timeIntervalSince1970)) } ?? ""] + lines.map { $0.field.rawValue + "=" + $0.value }
        fingerprint = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension HomeStore {
    private static let shareGone = HomeError.missing("This is no longer shared with you.")

    /// Outside the numbered changes, like the requests themselves (ADR 065).
    private func shareTable() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS request_share(
            id TEXT PRIMARY KEY NOT NULL, request TEXT NOT NULL, sender TEXT NOT NULL, recipient TEXT NOT NULL, shown TEXT NOT NULL,
            handoff INTEGER NOT NULL, answer_by INTEGER NOT NULL, answer TEXT NOT NULL, version INTEGER NOT NULL, created INTEGER NOT NULL,
            answered INTEGER NOT NULL, withdrawn INTEGER NOT NULL
        )
        """)
    }

    private static let shareColumns = "id, request, sender, recipient, shown, handoff, answer_by, answer, version, created, answered, withdrawn"

    private static func share(_ row: CipherDatabase.Row) throws -> RequestShare {
        // 0 stands for none.
        func date(_ column: Int32) -> Date? { row.int(column) == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(row.int(column))) }
        guard let answer = RequestShare.Answer(rawValue: row.text(7)) else { throw HomeError.storage }
        return RequestShare(id: try row.uuid(0), request: try row.uuid(1), sender: try row.uuid(2), recipient: try row.uuid(3),
                            shown: try JSONDecoder().decode([RequestShare.Shown].self, from: row.data(4)), handoff: row.int(5) == 1,
                            answerBy: date(6), answer: answer, version: row.int(8), created: Date(timeIntervalSince1970: TimeInterval(row.int(9))),
                            answered: date(10), withdrawn: date(11))
    }

    /// Everything the reporter shared of one request, withdrawn ones too, so they can see what went where.
    func shares(of request: UUID, by sender: UUID) throws -> [RequestShare] {
        try db.locked {
            try shareTable()
            return try db.rows("SELECT \(Self.shareColumns) FROM request_share WHERE request = ? AND sender = ? ORDER BY created, rowid",
                               [.text(request.uuidString), .text(sender.uuidString)], read: Self.share)
        }
    }

    /// What is shared with this person now. A withdrawn share, or one from someone who is gone, isn't there at all.
    func sharedWith(_ recipient: UUID) throws -> [RequestShare] {
        try db.locked {
            try shareTable()
            return try db.rows("""
            SELECT \(Self.shareColumns) FROM request_share WHERE recipient = ? AND withdrawn = 0
                AND sender IN (SELECT id FROM account WHERE status = 'active' AND role != 'child') ORDER BY created DESC, rowid DESC
            """, [.text(recipient.uuidString)], read: Self.share)
        }
    }

    func sharedWith(_ recipient: UUID, id: UUID) throws -> RequestShare {
        guard let found = try sharedWith(recipient).first(where: { $0.id == id }) else { throw Self.shareGone }
        return found
    }

    /// Only what the reporter saw: the same words, the same person in the same role, the same version of the request.
    func share(_ preview: SharePreview, fingerprint: String, of request: HouseholdRequest, by sender: UUID, now: Date = Date()) throws -> RequestShare {
        guard preview.fingerprint == fingerprint else {
            throw HomeError.busy("Something changed since you looked: the request, the person or their role. Look at what would be shared again.")
        }
        guard !request.state.isClosed else { throw HomeError.busy("This request is closed.") }
        let share = RequestShare(id: UUID(), request: request.id, sender: sender, recipient: preview.recipient,
                                 shown: preview.lines.map { RequestShare.Shown(field: $0.field, value: $0.value) }, handoff: preview.handoff,
                                 answerBy: preview.answerBy, answer: preview.handoff ? .waiting : .none, version: preview.version, created: now)
        return try db.locked {
            try db.transaction {
                try shareTable()
                let earlier = try db.rows("SELECT \(Self.shareColumns) FROM request_share WHERE request = ? AND sender = ? AND withdrawn = 0",
                                          [.text(request.id.uuidString), .text(sender.uuidString)], read: Self.share)
                guard earlier.count < 10 else { throw HomeError.invalid("This request is shared with enough people. Withdraw a share first.") }
                // One person at a time can be asked to take it on, or have it.
                if share.handoff, earlier.contains(where: { $0.answer == .accepted || ($0.answer == .waiting && !$0.ranOut(now: now)) }) {
                    throw HomeError.busy("Someone has already been asked to take this on. Withdraw that first.")
                }
                let shown = String(decoding: try JSONEncoder().encode(share.shown), as: UTF8.self)
                try db.execute("INSERT INTO request_share VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0)", [
                    .text(share.id.uuidString), .text(share.request.uuidString), .text(sender.uuidString), .text(share.recipient.uuidString), .text(shown),
                    .int(share.handoff ? 1 : 0), .int(share.answerBy.map { Int($0.timeIntervalSince1970) } ?? 0), .text(share.answer.rawValue),
                    .int(share.version), .int(Int(now.timeIntervalSince1970))])
                return share
            }
        }
    }

    /// From then on the recipient finds nothing, and a late answer changes nothing. What they already saw can't be taken back.
    func withdraw(_ id: UUID, of request: UUID, by sender: UUID, now: Date = Date()) throws {
        try db.locked {
            try shareTable()
            try db.execute("UPDATE request_share SET withdrawn = ? WHERE id = ? AND request = ? AND sender = ? AND withdrawn = 0",
                           [.int(Int(now.timeIntervalSince1970)), .text(id.uuidString), .text(request.uuidString), .text(sender.uuidString)])
            guard db.changes == 1 else { throw HomeError.missing("This share has already been withdrawn.") }
        }
    }

    /// When the request itself goes.
    func withdrawAll(of request: UUID, by sender: UUID, now: Date = Date()) throws {
        try db.locked {
            try shareTable()
            try db.execute("UPDATE request_share SET withdrawn = ? WHERE request = ? AND sender = ? AND withdrawn = 0",
                           [.int(Int(now.timeIntervalSince1970)), .text(request.uuidString), .text(sender.uuidString)])
        }
    }

    /// Once. The same answer again changes nothing; the other answer is refused, so two tabs can't hand it over twice.
    func answer(_ id: UUID, accept: Bool, by recipient: UUID, now: Date = Date()) throws -> RequestShare {
        try db.locked {
            try db.transaction {
                try shareTable()
                let actor = try active(recipient)
                guard actor.role.canChat else { throw HomeError.childChat }
                guard var share = try db.rows("""
                SELECT \(Self.shareColumns) FROM request_share WHERE id = ? AND recipient = ? AND withdrawn = 0
                    AND sender IN (SELECT id FROM account WHERE status = 'active' AND role != 'child')
                """, [.text(id.uuidString), .text(recipient.uuidString)], read: Self.share).first else { throw Self.shareGone }
                let wanted: RequestShare.Answer = accept ? .accepted : .declined
                guard share.handoff else { throw HomeError.invalid("Nothing was asked of you here.") }
                if share.answer == wanted { return share }
                guard share.answer == .waiting else { throw HomeError.busy("You already answered this.") }
                guard !share.ranOut(now: now) else { throw HomeError.busy("The time to answer has passed, so it is still theirs.") }
                share.answer = wanted
                share.answered = now
                try db.execute("UPDATE request_share SET answer = ?, answered = ? WHERE id = ?", [.text(wanted.rawValue), .int(Int(now.timeIntervalSince1970)), .text(id.uuidString)])
                return share
            }
        }
    }

    /// Who has the request now: whoever accepted it, while that share stands and they can still use Home, or else the sender.
    func responsible(for request: HouseholdRequest, among shares: [RequestShare]) throws -> UUID {
        guard let taken = shares.first(where: { $0.answer == .accepted && $0.withdrawn == nil }),
              let person = try? db.locked({ try active(taken.recipient) }), person.role.canChat else { return request.requester }
        return taken.recipient
    }
}

extension HomeServer {
    /// A share as the reporter sees it.
    struct SentShareView: Encodable {
        let id: UUID
        let recipient: String
        let lines: [SharePreview.Line]
        let handoff: Bool
        let answer: RequestShare.Answer
        let answerBy: Date?
        let ranOut: Bool
        let withdrawn: Bool
        let created: Date
    }

    /// A share as the recipient sees it: the words they were shown, who from, and what is asked of them. Nothing else.
    struct ReceivedShareView: Encodable {
        let id: UUID
        let from: String
        let lines: [SharePreview.Line]
        let handoff: Bool
        let answer: RequestShare.Answer
        let answerBy: Date?
        let ranOut: Bool
        let created: Date
    }

    static func lines(_ share: RequestShare) -> [SharePreview.Line] { share.shown.map { .init(field: $0.field, label: $0.field.label, value: $0.value) } }

    /// Someone the reporter may choose: an active adult other than themselves.
    private func recipient(_ id: UUID, for sender: Account) throws -> Account {
        guard id != sender.id, let person = try? store.db.locked({ try store.active(id) }), person.role.canChat else {
            throw HomeError.missing("Choose an adult in this home.")
        }
        return person
    }

    func addRequestShares(to router: Router<BasicRequestContext>) {
        struct Choice: Decodable {
            let to: UUID
            let fields: [RequestShare.Field]
            var handoff: Bool?
            var answerBy: String?
        }
        struct Agreed: Decodable {
            let to: UUID
            let fields: [RequestShare.Field]
            var handoff: Bool?
            var answerBy: String?
            let fingerprint: String
        }
        struct Answer: Decodable {
            let accept: Bool
        }
        struct Fix: Decodable {
            let text: String
        }
        struct Someone: Encodable {
            let id: UUID
            let name: String
        }
        func preview(_ request: HouseholdRequest, _ to: UUID, _ fields: [RequestShare.Field], _ handoff: Bool?, _ answerBy: String?, for account: Account, now: Date) throws -> SharePreview {
            let person = try self.recipient(to, for: account)
            var by: Date?
            if handoff == true {
                if let answerBy, !answerBy.isEmpty {
                    guard let date = ISO8601DateFormatter().date(from: answerBy), date > now, date.timeIntervalSince(now) <= RequestShare.longestAnswerTime else {
                        throw HomeError.invalid("Choose a time to answer within the next 30 days.")
                    }
                    by = date
                } else {
                    by = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + RequestShare.answerTime).rounded(.down))
                }
            }
            return try SharePreview(request, to: person, fields: fields, handoff: handoff == true, answerBy: by)
        }

        router.get("/api/requests/people") { request, _ in
            let account = try self.requester(request)
            return try Self.json(try self.store.people().filter { $0.status == .active && $0.role.canChat && $0.id != account.id }.map { Someone(id: $0.id, name: $0.name) })
        }
        // Shows exactly what would be shared, and with whom. Nothing is saved.
        router.post("/api/requests/:id/share") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Choice.self, request)
            let account = try self.requester(request)
            let found = try self.store.chats(of: account).request(try Self.id(context))
            return try Self.json(try preview(found, form.to, form.fields, form.handoff, form.answerBy, for: account, now: Date()))
        }
        router.post("/api/requests/:id/shares") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Agreed.self, request)
            let account = try self.requester(request), chats = try self.store.chats(of: account)
            let found = try chats.request(try Self.id(context))
            let shown = try preview(found, form.to, form.fields, form.handoff, form.answerBy, for: account, now: Date())
            _ = try self.store.share(shown, fingerprint: form.fingerprint, of: found, by: account.id)
            return try self.requestView(found, of: account)
        }
        router.delete("/api/requests/:id/shares/:share") { request, context in
            let account = try self.requester(request), chats = try self.store.chats(of: account)
            let found = try chats.request(try Self.id(context))
            guard let share = context.parameters.get("share").flatMap(UUID.init(uuidString:)) else { throw HomeError.missing("This share has already been withdrawn.") }
            try self.store.withdraw(share, of: found.id, by: account.id)
            return try self.requestView(found, of: account)
        }
        router.get("/api/shared") { request, _ in
            let account = try self.requester(request), names = try self.names(), now = Date()
            return try Self.json(try self.store.sharedWith(account.id).map {
                ReceivedShareView(id: $0.id, from: names[$0.sender] ?? "", lines: Self.lines($0), handoff: $0.handoff, answer: $0.answer,
                                  answerBy: $0.answerBy, ranOut: $0.ranOut(now: now), created: $0.created)
            })
        }
        router.post("/api/shared/:id/answer") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Answer.self, request)
            let account = try self.requester(request), names = try self.names(), now = Date()
            let share = try self.store.answer(try Self.id(context), accept: form.accept, by: account.id, now: now)
            return try Self.json(ReceivedShareView(id: share.id, from: names[share.sender] ?? "", lines: Self.lines(share), handoff: share.handoff,
                                                   answer: share.answer, answerBy: share.answerBy, ranOut: share.ranOut(now: now), created: share.created))
        }
        // The person who took it on says it is fixed. It still waits for the reporter.
        router.post("/api/shared/:id/fix") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Fix.self, request)
            let account = try self.requester(request)
            let share = try self.store.sharedWith(account.id, id: try Self.id(context))
            guard share.answer == .accepted else { throw HomeError.busy("Accept it before you say it is fixed.") }
            let sender = try self.store.db.locked { try self.store.active(share.sender) }
            let theirs = try self.store.chats(of: sender)
            let current = try theirs.request(share.request)
            _ = try theirs.takeStep(.fix, on: share.request, version: current.version, text: form.text, by: account.id)
            return try Self.json(["said": true])
        }
    }
}
