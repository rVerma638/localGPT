import ChatCore
import Foundation
import Hummingbird

/// Something an adult asked Home to look after, like "Kitchen tap dripping again". It outlives the chat it came from,
/// a finished run and a restart, and stays open until the person who reported it says it is done.
///
/// It lives in the reporter's own file, beside their chats, so no other account can find it. Sharing parts of it with
/// someone else (#176) will copy only the chosen fields out.
struct HouseholdRequest: Encodable, Equatable {
    enum State: String, Codable {
        case open
        /// Someone says it is fixed. Only the reporter can confirm that.
        case awaitingConfirmation
        case resolved, cancelled

        var isClosed: Bool { self == .resolved || self == .cancelled }
    }

    struct Evidence: Codable, Equatable {
        enum Kind: String, Codable {
            case created, changed, proposedFix, result, stillBroken, confirmed, cancelled
        }

        let at: Date
        let kind: Kind
        /// Who said it. An account's ID, because names change.
        let by: UUID
        let text: String
    }

    let id: UUID
    let requester: UUID
    var responsible: UUID
    var title: String
    var nextStep: String
    var checkAt: Date?
    var closing: String
    /// Only ever for the reporter, like "in meetings until three". It is never offered for sharing.
    var note: String
    /// The chat it started from, if any. Only the link is kept: the conversation stays where it was.
    let chat: UUID?
    var state: State
    /// Goes up with every change. A change that names an older one is refused, so two tabs can't overwrite each other.
    var version: Int
    let created: Date
    var updated: Date
    var evidence: [Evidence]

    /// What makes two submissions the same. A replayed one with these gives back the request it made.
    fileprivate var submitted: [String] { [title, nextStep, checkAt.map { String(Int($0.timeIntervalSince1970)) } ?? "", closing, note, chat?.uuidString ?? ""] }

    static let limit = 500
    static let defaultClosing = "The person who reported it says it is fixed."
}

/// What a request's form may hold. Each text is checked here, once, for every route.
struct RequestFields: Decodable {
    var title: String?
    var nextStep: String?
    /// An ISO 8601 time. An empty string takes it away.
    var checkAt: String?
    var closing: String?
    var note: String?

    fileprivate static func text(_ value: String?, _ name: String, up to: Int, required: Bool = false) throws -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if required, text.isEmpty { throw HomeError.invalid("Say in a few words what needs looking after.") }
        guard text.count <= to else { throw HomeError.invalid("Write the \(name) in up to \(to) characters.") }
        guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" }) else {
            throw HomeError.invalid("The \(name) has a character that can’t be shown.")
        }
        return text
    }

    fileprivate static func time(_ value: String?) throws -> Date?? {
        guard let value else { return nil }
        if value.isEmpty { return .some(nil) }
        guard let date = ISO8601DateFormatter().date(from: value) else { throw HomeError.invalid("Choose a time to check again.") }
        return .some(date)
    }
}

extension ChatStore {
    private static let removed = HomeError.missing("This request has been removed, or isn’t yours.")
    static let staleRequest = HomeError.busy("This request changed since you opened it. Look at it again before you change it.")
    private static let closedRequest = HomeError.busy("This request is closed.")

    /// The table sits outside the numbered changes to this file while another change to it (#173) is under review, so
    /// neither has to wait for the other. The first change to its columns moves it into that list.
    private func requestTable() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS request(
            id TEXT PRIMARY KEY NOT NULL, submission TEXT NOT NULL UNIQUE, body TEXT NOT NULL, updated INTEGER NOT NULL
        )
        """)
    }

    private func decoded(_ row: CipherDatabase.Row) throws -> HouseholdRequest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(StoredRequest.self, from: row.data(0)).request
    }

    private func saveRequest(_ request: HouseholdRequest, submission: String? = nil) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let body = String(decoding: try encoder.encode(StoredRequest(request)), as: UTF8.self)
        if let submission {
            try db.execute("INSERT INTO request VALUES (?, ?, ?, ?)", [.text(request.id.uuidString), .text(submission), .text(body), .int(Int(request.updated.timeIntervalSince1970))])
        } else {
            try db.execute("UPDATE request SET body = ?, updated = ? WHERE id = ?", [.text(body), .int(Int(request.updated.timeIntervalSince1970)), .text(request.id.uuidString)])
        }
    }

    /// Call it inside `locked`.
    private func found(_ id: UUID) throws -> HouseholdRequest {
        try requestTable()
        guard let request = try db.rows("SELECT body FROM request WHERE id = ?", [.text(id.uuidString)], read: decoded).first else { throw Self.removed }
        return request
    }

    func requests() throws -> [HouseholdRequest] {
        try db.locked {
            try requestTable()
            return try db.rows("SELECT body FROM request ORDER BY updated DESC, rowid DESC", read: decoded)
        }
    }

    func request(_ id: UUID) throws -> HouseholdRequest { try db.locked { try found(id) } }

    /// `submission` is chosen by the page for each new request. Sending it again, as after a lost answer, gives back the
    /// same request. With other words it is refused, because it could only be a mistake.
    func addRequest(_ fields: RequestFields, submission: String, chat: UUID?, by person: UUID, now: Date = Date()) throws -> HouseholdRequest {
        let key = submission.trimmingCharacters(in: .whitespaces)
        guard (8...64).contains(key.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw HomeError.invalid("Something was missing. Reload the page and try again.")
        }
        let title = try RequestFields.text(fields.title ?? "", "description", up: 200, required: true) ?? ""
        let request = HouseholdRequest(
            id: UUID(), requester: person, responsible: person, title: title,
            nextStep: try RequestFields.text(fields.nextStep, "next step", up: 300) ?? "",
            checkAt: try RequestFields.time(fields.checkAt) ?? nil,
            closing: (try RequestFields.text(fields.closing, "closing condition", up: 300)).flatMap { $0.isEmpty ? nil : $0 } ?? HouseholdRequest.defaultClosing,
            note: try RequestFields.text(fields.note, "private note", up: 500) ?? "",
            chat: chat, state: .open, version: 1, created: now, updated: now,
            evidence: [HouseholdRequest.Evidence(at: now, kind: .created, by: person, text: title)])
        return try db.locked {
            try db.transaction {
                try requestTable()
                if let earlier = try db.rows("SELECT body FROM request WHERE submission = ?", [.text(key)], read: decoded).first {
                    guard earlier.submitted == request.submitted else { throw HomeError.busy("This request was already sent with other words. Reload the page to see it.") }
                    return earlier
                }
                guard try db.rows("SELECT count(*) FROM request", read: { $0.int(0) })[0] < HouseholdRequest.limit else {
                    throw HomeError.invalid("You have \(HouseholdRequest.limit) requests. Remove a closed one first.")
                }
                try saveRequest(request, submission: key)
                return request
            }
        }
    }

    /// Changes only what is named, if `version` is the one that was seen.
    func changeRequest(_ id: UUID, _ fields: RequestFields, version: Int, by person: UUID, now: Date = Date()) throws -> HouseholdRequest {
        let title = try RequestFields.text(fields.title, "description", up: 200, required: true)
        let nextStep = try RequestFields.text(fields.nextStep, "next step", up: 300), closing = try RequestFields.text(fields.closing, "closing condition", up: 300)
        let note = try RequestFields.text(fields.note, "private note", up: 500), checkAt = try RequestFields.time(fields.checkAt)
        return try update(id, version: version) { request in
            var changed: [String] = []
            if let title, title != request.title { request.title = title; changed.append("description") }
            if let nextStep, nextStep != request.nextStep { request.nextStep = nextStep; changed.append("next step") }
            if let closing, !closing.isEmpty, closing != request.closing { request.closing = closing; changed.append("closing condition") }
            if let checkAt, checkAt != request.checkAt { request.checkAt = checkAt; changed.append("check time") }
            // The note is private, so the record says that it changed and not what it says.
            if let note, note != request.note { request.note = note; changed.append("private note") }
            guard !changed.isEmpty else { return false }
            request.evidence.append(.init(at: now, kind: .changed, by: person, text: "Changed the " + changed.joined(separator: ", ")))
            return true
        }
    }

    enum RequestStep: String, Decodable {
        /// Someone says it is done. It waits for the reporter.
        case fix
        /// A run or check finished. That alone closes nothing.
        case result
        /// The reporter says it still isn't right.
        case stillBroken
        case confirm, cancel
    }

    func takeStep(_ step: RequestStep, on id: UUID, version: Int, text: String?, by person: UUID, now: Date = Date()) throws -> HouseholdRequest {
        let said = try RequestFields.text(text, "note", up: 500) ?? ""
        return try update(id, version: version) { request in
            let reporter = person == request.requester
            switch step {
            case .fix:
                guard !said.isEmpty else { throw HomeError.invalid("Say what was done.") }
                request.state = .awaitingConfirmation
                request.evidence.append(.init(at: now, kind: .proposedFix, by: person, text: said))
            case .result:
                guard !said.isEmpty else { throw HomeError.invalid("Say what was found.") }
                request.evidence.append(.init(at: now, kind: .result, by: person, text: said))
            case .stillBroken:
                guard reporter else { throw HomeError.notYours }
                request.state = .open
                request.evidence.append(.init(at: now, kind: .stillBroken, by: person, text: said.isEmpty ? "Still not fixed." : said))
            case .confirm:
                // Only the reporter, and only about a fix that they saw.
                guard reporter else { throw HomeError.notYours }
                guard request.state == .awaitingConfirmation else { throw HomeError.busy("Nobody has said that it is fixed yet.") }
                request.state = .resolved
                request.evidence.append(.init(at: now, kind: .confirmed, by: person, text: said.isEmpty ? "Confirmed that it is fixed." : said))
            case .cancel:
                guard reporter else { throw HomeError.notYours }
                request.state = .cancelled
                request.evidence.append(.init(at: now, kind: .cancelled, by: person, text: said.isEmpty ? "Cancelled." : said))
            }
            return true
        }
    }

    /// Only a closed one can go, so an open request is never lost by a slip.
    func removeRequest(_ id: UUID) throws -> [HouseholdRequest] {
        try db.locked {
            let request = try found(id)
            guard request.state.isClosed else { throw HomeError.busy("Cancel this request before you remove it.") }
            try db.execute("DELETE FROM request WHERE id = ?", [.text(id.uuidString)])
            return try db.rows("SELECT body FROM request ORDER BY updated DESC, rowid DESC", read: decoded)
        }
    }

    /// `change` returns whether anything changed. Nothing is saved, and the version stays, when it didn't.
    private func update(_ id: UUID, version: Int, now: Date = Date(), _ change: (inout HouseholdRequest) throws -> Bool) throws -> HouseholdRequest {
        try db.locked {
            try db.transaction {
                var request = try found(id)
                guard request.version == version else { throw Self.staleRequest }
                guard !request.state.isClosed else { throw Self.closedRequest }
                guard request.evidence.count < 200 else { throw HomeError.invalid("This request has a long history. Start a new one.") }
                guard try change(&request) else { return request }
                request.version += 1
                request.updated = max(now, request.updated)
                try saveRequest(request)
                return request
            }
        }
    }
}

/// The saved form. Kept apart from the view, so what is saved doesn't change when the page wants something else.
private struct StoredRequest: Codable {
    let id: UUID
    let requester: UUID
    let responsible: UUID
    let title: String
    let nextStep: String
    let checkAt: Date?
    let closing: String
    let note: String
    let chat: UUID?
    let state: HouseholdRequest.State
    let version: Int
    let created: Date
    let updated: Date
    let evidence: [HouseholdRequest.Evidence]

    init(_ request: HouseholdRequest) {
        id = request.id
        requester = request.requester
        responsible = request.responsible
        title = request.title
        nextStep = request.nextStep
        checkAt = request.checkAt
        closing = request.closing
        note = request.note
        chat = request.chat
        state = request.state
        version = request.version
        created = request.created
        updated = request.updated
        evidence = request.evidence
    }

    var request: HouseholdRequest {
        HouseholdRequest(id: id, requester: requester, responsible: responsible, title: title, nextStep: nextStep, checkAt: checkAt, closing: closing,
                         note: note, chat: chat, state: state, version: version, created: created, updated: updated, evidence: evidence)
    }
}

extension HomeServer {
    /// A request as its reporter sees it, with names in place of accounts.
    private struct RequestView: Encodable {
        struct Entry: Encodable {
            let at: Date
            let kind: HouseholdRequest.Evidence.Kind
            let by: String
            let text: String
        }

        let id: UUID
        let title: String
        let requester: String
        let responsible: String
        let nextStep: String
        let checkAt: Date?
        let closing: String
        let note: String
        let chat: UUID?
        let state: HouseholdRequest.State
        let version: Int
        let created: Date
        let updated: Date
        let evidence: [Entry]
        /// True while nothing of it is shared with anyone.
        let isPrivate: Bool
        /// Names of the people who can see part of it now.
        let sharedWith: [String]
        /// Every share, withdrawn ones too, with exactly what it showed.
        let shares: [SentShareView]

        enum CodingKeys: String, CodingKey {
            case id, title, requester, responsible, nextStep, checkAt, closing, note, chat, state, version, created, updated, evidence, sharedWith, shares
            case isPrivate = "private"
        }

        init(_ request: HouseholdRequest, names: [UUID: String], shares: [RequestShare] = [], responsible person: UUID? = nil, now: Date = Date()) {
            let name: (UUID) -> String = { names[$0] ?? "Someone who has left" }
            id = request.id
            title = request.title
            requester = name(request.requester)
            responsible = name(person ?? request.responsible)
            nextStep = request.nextStep
            checkAt = request.checkAt
            closing = request.closing
            note = request.note
            chat = request.chat
            state = request.state
            version = request.version
            created = request.created
            updated = request.updated
            evidence = request.evidence.map { Entry(at: $0.at, kind: $0.kind, by: name($0.by), text: $0.text) }
            let standing = shares.filter { $0.withdrawn == nil }
            isPrivate = standing.isEmpty
            sharedWith = Array(Set(standing.map { name($0.recipient) })).sorted()
            self.shares = shares.map {
                SentShareView(id: $0.id, recipient: name($0.recipient), lines: HomeServer.lines($0), handoff: $0.handoff, answer: $0.answer,
                              answerBy: $0.answerBy, ranOut: $0.ranOut(now: now), withdrawn: $0.withdrawn != nil, created: $0.created)
            }
        }
    }

    /// Adults only, and only while the household has turned requests on. Someone else's request reads as missing.
    func requester(_ request: Request) throws -> Account {
        let account = try reader(request)
        guard try store.isOn(.requests) else { throw HomeError.missing("Requests aren’t on in this home. An admin can turn them on.") }
        return account
    }

    func names() throws -> [UUID: String] {
        Dictionary(try store.people().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// With what was shared, and who has it now.
    func requestView(_ request: HouseholdRequest, of account: Account) throws -> Response {
        try Self.json(try view(request, of: account, names: try names()))
    }

    private func view(_ request: HouseholdRequest, of account: Account, names: [UUID: String]) throws -> RequestView {
        let shares = try store.shares(of: request.id, by: account.id)
        return RequestView(request, names: names, shares: shares, responsible: try store.responsible(for: request, among: shares))
    }

    func addRequests(to router: Router<BasicRequestContext>) {
        struct New: Decodable {
            let submission: String
            let title: String
            var nextStep: String?
            var checkAt: String?
            var closing: String?
            var note: String?
            var chat: UUID?
        }
        struct Change: Decodable {
            let version: Int
            var title: String?
            var nextStep: String?
            var checkAt: String?
            var closing: String?
            var note: String?
        }
        struct Step: Decodable {
            let version: Int
            let step: ChatStore.RequestStep
            var text: String?
        }
        router.get("/api/requests") { request, _ in
            let account = try self.requester(request), names = try self.names()
            return try Self.json(try self.store.chats(of: account).requests().map { try self.view($0, of: account, names: names) })
        }
        router.get("/api/requests/:id") { request, context in
            let account = try self.requester(request)
            return try self.requestView(try self.store.chats(of: account).request(try Self.id(context)), of: account)
        }
        router.post("/api/requests") { request, _ in
            _ = try self.reader(request)
            let form = try await Self.body(New.self, request)
            // Checked again, because a slow form could outlast the person's access.
            let account = try self.requester(request), chats = try self.store.chats(of: account)
            // Only one of their own chats, and only its link.
            if let chat = form.chat { _ = try chats.chat(chat) }
            let fields = RequestFields(title: form.title, nextStep: form.nextStep, checkAt: form.checkAt, closing: form.closing, note: form.note)
            return try self.requestView(try chats.addRequest(fields, submission: form.submission, chat: form.chat, by: account.id), of: account)
        }
        router.patch("/api/requests/:id") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Change.self, request)
            let account = try self.requester(request)
            let fields = RequestFields(title: form.title, nextStep: form.nextStep, checkAt: form.checkAt, closing: form.closing, note: form.note)
            return try self.requestView(try self.store.chats(of: account).changeRequest(try Self.id(context), fields, version: form.version, by: account.id), of: account)
        }
        router.post("/api/requests/:id/steps") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Step.self, request)
            let account = try self.requester(request)
            return try self.requestView(try self.store.chats(of: account).takeStep(form.step, on: try Self.id(context), version: form.version, text: form.text, by: account.id), of: account)
        }
        router.delete("/api/requests/:id") { request, context in
            let account = try self.requester(request), names = try self.names()
            let id = try Self.id(context), chats = try self.store.chats(of: account), left = try chats.removeRequest(id)
            try self.store.withdrawAll(of: id, by: account.id)
            try chats.removeChecks(of: id)
            return try Self.json(try left.map { try self.view($0, of: account, names: names) })
        }
    }
}
