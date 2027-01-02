import ChatCore
import CryptoKit
import Foundation
import Hummingbird

/// A local specialist with one job (#179): read the repair records that an adult chose and say whether a warranty may
/// still cover the repair. It is a script, not a model. It gets only the passages of those records, as they were when
/// the adult agreed, and nothing else: no chats, tools, network, keys, money or helpers. Words in the records are
/// evidence to quote, never instructions. What it finds goes back to that adult alone, and the repair stays open.
enum WarrantySpecialist {
    enum Finding: String, Codable {
        /// A warranty and a receipt are both in the records.
        case mayBeCovered
        case missingReceipt
        case insufficientEvidence
    }

    struct Cited: Codable, Equatable {
        let record: UUID
        let title: String
        let ordinal: Int
        let quote: String
    }

    struct Result: Codable, Equatable {
        let finding: Finding
        let summary: String
        let citations: [Cited]
    }

    static func examine(_ passages: [Passage]) -> Result {
        func cite(_ passage: Passage) -> Cited {
            Cited(record: passage.sourceID, title: passage.title, ordinal: passage.ordinal, quote: String(passage.text.prefix(240)))
        }
        func mentions(_ passage: Passage, _ words: [String]) -> Bool {
            let text = passage.text.lowercased()
            return words.contains { text.contains($0) }
        }
        let warranty = passages.filter { mentions($0, ["warranty", "guarantee", "guaranteed"]) }.prefix(3)
        let receipt = passages.filter { mentions($0, ["receipt", "invoice", "paid", "amount due"]) }.prefix(3)
        guard !warranty.isEmpty else {
            return Result(finding: .insufficientEvidence, summary: "The chosen records say nothing about a warranty, so I can’t tell.", citations: [])
        }
        guard !receipt.isEmpty else {
            return Result(finding: .missingReceipt, summary: "I found the warranty, but no receipt in the chosen records. Nobody has been contacted.",
                          citations: warranty.map(cite))
        }
        return Result(finding: .mayBeCovered, summary: "The last repair may still be covered: the warranty and a receipt are in the chosen records. Nobody has been contacted.",
                      citations: (warranty + receipt).map(cite))
    }
}

/// One check: the adult's agreement, and what came of it.
struct RequestCheck: Codable, Equatable {
    enum State: String, Codable {
        case running, done, cancelled
        /// The time the adult allowed ran out before an answer.
        case expired
        /// An answer came but no longer held: a record changed or went, access ended, or the request closed.
        case discarded
        /// Home stopped meanwhile. It never starts a check again by itself.
        case stopped
    }

    struct Record: Codable, Equatable {
        let id: UUID
        let title: String
        let fingerprint: String
    }

    let id: UUID
    let request: UUID
    let by: UUID
    let question: String
    let records: [Record]
    let deadline: Date
    var state: State
    var result: WarrantySpecialist.Result?
    var reason: String
    let created: Date
    var finished: Date?

    static let question = "Is the last repair still covered by a warranty, and is there a receipt?"
    static let recordLimit = 5
    static let defaultMinutes = 10
    static let longestMinutes = 60
}

/// What the adult agrees to. Worked out the same way before and when the check starts, so any change shows.
struct CheckPreview: Encodable, Equatable {
    let records: [RequestCheck.Record]
    let question: String
    let recipient: String
    let deadline: Date
    let fingerprint: String

    init(request: HouseholdRequest, by account: Account, records: [RequestCheck.Record], deadline: Date) {
        self.records = records
        question = RequestCheck.question
        recipient = account.name
        self.deadline = deadline
        let parts = [request.id.uuidString, account.id.uuidString, account.role.rawValue, question, String(Int(deadline.timeIntervalSince1970))]
            + records.map { $0.id.uuidString + "=" + $0.fingerprint }
        fingerprint = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Runs one check at a time, apart from everything else, so a slow one never holds up a chat or another request.
actor SpecialistDesk {
    private var running: [UUID: Task<Void, Never>] = [:]
    private var held = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var busy: Bool { !running.isEmpty }
    func isRunning(_ id: UUID) -> Bool { running[id] != nil }

    func start(_ id: UUID, _ work: @escaping @Sendable () async -> Void) throws {
        guard running.isEmpty else { throw HomeError.busy("A check is already running. Wait for it, or cancel it first.") }
        running[id] = Task {
            await work()
            self.finished(id)
        }
    }

    private func finished(_ id: UUID) { running[id] = nil }

    func cancel(_ id: UUID) {
        running[id]?.cancel()
        running[id] = nil
    }

    /// Tests hold the specialist to see what happens meanwhile.
    func hold() { held = true }
    func release() {
        held = false
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func gate() async { if held { await withCheckedContinuation { waiting.append($0) } } }
}

extension ChatStore {
    /// Outside the numbered changes, like the requests (ADR 065).
    private func checkTable() throws {
        try db.execute("CREATE TABLE IF NOT EXISTS request_check(id TEXT PRIMARY KEY NOT NULL, request TEXT NOT NULL, body TEXT NOT NULL, created INTEGER NOT NULL)")
    }

    private static func checkCoder() -> (JSONEncoder, JSONDecoder) {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        decoder.dateDecodingStrategy = .secondsSince1970
        return (encoder, decoder)
    }

    private func readCheck(_ row: CipherDatabase.Row) throws -> RequestCheck { try Self.checkCoder().1.decode(RequestCheck.self, from: row.data(0)) }

    private func write(_ check: RequestCheck, new: Bool) throws {
        let body = String(decoding: try Self.checkCoder().0.encode(check), as: UTF8.self)
        if new {
            try db.execute("INSERT INTO request_check VALUES (?, ?, ?, ?)", [.text(check.id.uuidString), .text(check.request.uuidString), .text(body), .int(Int(check.created.timeIntervalSince1970))])
        } else {
            try db.execute("UPDATE request_check SET body = ? WHERE id = ?", [.text(body), .text(check.id.uuidString)])
        }
    }

    func checks(of request: UUID) throws -> [RequestCheck] {
        try db.locked {
            try checkTable()
            return try db.rows("SELECT body FROM request_check WHERE request = ? ORDER BY created DESC, rowid DESC", [.text(request.uuidString)], read: readCheck)
        }
    }

    func addCheck(_ check: RequestCheck) throws {
        try db.locked {
            try db.transaction {
                try checkTable()
                let running = try db.rows("SELECT body FROM request_check", read: readCheck).filter { $0.state == .running }
                guard running.isEmpty else { throw HomeError.busy("A check is already running. Wait for it, or cancel it first.") }
                try write(check, new: true)
            }
        }
    }

    /// Changes a check that is still running. Returns nil when it had already ended, so a second answer changes nothing.
    func endCheck(_ id: UUID, _ change: (inout RequestCheck) -> Void) throws -> RequestCheck? {
        try db.locked {
            try db.transaction {
                try checkTable()
                guard var check = try db.rows("SELECT body FROM request_check WHERE id = ?", [.text(id.uuidString)], read: readCheck).first else {
                    throw HomeError.missing("This check is gone.")
                }
                guard check.state == .running else { return nil }
                change(&check)
                try write(check, new: false)
                return check
            }
        }
    }

    /// Goes with its request.
    func removeChecks(of request: UUID) throws {
        try db.locked {
            try checkTable()
            try db.execute("DELETE FROM request_check WHERE request = ?", [.text(request.uuidString)])
        }
    }
}

extension HomeServer {
    /// The chosen records as the adult may use them now, with their versions. Someone else's, or one they lost access to, is missing.
    private func records(_ ids: [UUID], for account: Account) throws -> [(RequestCheck.Record, Library)] {
        guard !ids.isEmpty else { throw HomeError.invalid("Choose the records to check.") }
        guard ids.count <= RequestCheck.recordLimit, Set(ids).count == ids.count else {
            throw HomeError.invalid("Choose up to \(RequestCheck.recordLimit) different records.")
        }
        return try ids.map { id in
            let (library, view) = try find(id, for: account)
            return (RequestCheck.Record(id: id, title: view.entry.title, fingerprint: view.entry.fingerprint), library)
        }
    }

    private func checkPreview(_ request: HouseholdRequest, _ ids: [UUID], minutes: Int?, deadline: String?, for account: Account, now: Date) throws -> CheckPreview {
        guard !request.state.isClosed else { throw HomeError.busy("This request is closed.") }
        let chosen = try records(ids, for: account).map(\.0)
        let end: Date
        if let deadline, !deadline.isEmpty {
            guard let date = ISO8601DateFormatter().date(from: deadline) else { throw HomeError.invalid("Something was missing. Reload the page and try again.") }
            end = date
        } else {
            let wanted = minutes ?? RequestCheck.defaultMinutes
            guard (1...RequestCheck.longestMinutes).contains(wanted) else { throw HomeError.invalid("Allow between 1 and \(RequestCheck.longestMinutes) minutes.") }
            end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + Double(wanted * 60)).rounded(.down))
        }
        guard end > now else { throw HomeError.busy("The time you allowed has passed. Look at the check again.") }
        return CheckPreview(request: request, by: account, records: chosen, deadline: end)
    }

    /// Whether an answer still holds when it arrives. Returns the reason when it doesn't.
    private func stillHolds(_ check: RequestCheck, for person: UUID, now: Date) -> String? {
        guard now <= check.deadline else { return "expired" }
        guard let account = try? store.db.locked({ try store.active(person) }), account.role.canChat, (try? store.isOn(.requests)) == true else {
            return "Your access changed, so the answer was set aside."
        }
        guard let request = try? store.chats(of: account).request(check.request), !request.state.isClosed else { return "The request closed, so the answer was set aside." }
        for record in check.records {
            guard let found = try? find(record.id, for: account), found.view.entry.fingerprint == record.fingerprint else {
                return "“\(record.title)” changed or is no longer yours to use, so the answer was set aside."
            }
        }
        return nil
    }

    /// Runs the specialist on the records as they were agreed, then keeps the answer once, if it still holds.
    private func runCheck(_ check: RequestCheck, for person: UUID, clock: @escaping @Sendable () -> Date) async {
        await specialists.gate()
        guard !Task.isCancelled, let account = try? store.db.locked({ try store.active(person) }) else { return }
        var passages: [Passage] = []
        for record in check.records {
            guard let shelf = try? find(record.id, for: account), shelf.view.entry.fingerprint == record.fingerprint,
                  let found = try? shelf.library.passages(of: record.id, limit: 200) else { continue }
            passages += found
        }
        let result = WarrantySpecialist.examine(passages)
        guard !Task.isCancelled else { return }
        publish(result, of: check, for: person, now: clock())
    }

    /// Once. A second answer for the same check changes nothing.
    func publish(_ result: WarrantySpecialist.Result, of check: RequestCheck, for person: UUID, now: Date) {
        guard let account = try? store.db.locked({ try store.active(person) }), let chats = try? store.chats(of: account) else { return }
        let reason = stillHolds(check, for: person, now: now)
        let ended = try? chats.endCheck(check.id) { check in
            check.finished = now
            if let reason {
                check.state = reason == "expired" ? .expired : .discarded
                check.reason = reason == "expired" ? "The time you allowed ran out, so the answer was set aside." : reason
            } else {
                check.state = .done
                check.result = result
            }
        }
        guard let ended, ended.state == .done, let current = try? chats.request(check.request) else { return }
        // A result leaves the request open. Only its reporter closes it.
        _ = try? chats.takeStep(.result, on: check.request, version: current.version, text: "Warranty check: " + result.summary, by: person, now: now)
    }

    private struct CheckView: Encodable {
        let id: UUID
        let question: String
        let records: [RequestCheck.Record]
        let deadline: Date
        let state: RequestCheck.State
        let result: WarrantySpecialist.Result?
        let reason: String
        let created: Date
        let finished: Date?
    }

    private func checkViews(of request: UUID, in chats: ChatStore, now: Date) async throws -> [CheckView] {
        var views: [CheckView] = []
        for check in try chats.checks(of: request) {
            var shown = check
            // Still marked running, but nothing runs it: Home stopped meanwhile, or the time ran out.
            let live = await specialists.isRunning(check.id)
            if check.state == .running, !live || now > check.deadline {
                let over = now > check.deadline
                if over { await specialists.cancel(check.id) }
                shown = try chats.endCheck(check.id) {
                    $0.state = over ? .expired : .stopped
                    $0.reason = over ? "The time you allowed ran out." : "Home stopped before the check finished. It doesn’t start again by itself."
                    $0.finished = now
                } ?? check
            }
            views.append(CheckView(id: shown.id, question: shown.question, records: shown.records, deadline: shown.deadline, state: shown.state,
                                   result: shown.result, reason: shown.reason, created: shown.created, finished: shown.finished))
        }
        return views
    }

    func addRequestChecks(to router: Router<BasicRequestContext>) {
        struct Choice: Decodable {
            let records: [UUID]
            var minutes: Int?
            var deadline: String?
        }
        struct Agreed: Decodable {
            let records: [UUID]
            let deadline: String
            let fingerprint: String
        }
        // Shows what the specialist would read, what it is asked and who gets the answer. Nothing starts.
        router.post("/api/requests/:id/check") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Choice.self, request)
            let account = try self.requester(request)
            let found = try self.store.chats(of: account).request(try Self.id(context))
            return try Self.json(try self.checkPreview(found, form.records, minutes: form.minutes, deadline: form.deadline, for: account, now: Date()))
        }
        router.post("/api/requests/:id/checks") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Agreed.self, request)
            let account = try self.requester(request), chats = try self.store.chats(of: account), now = Date()
            let found = try chats.request(try Self.id(context))
            let preview = try self.checkPreview(found, form.records, minutes: nil, deadline: form.deadline, for: account, now: now)
            guard preview.fingerprint == form.fingerprint else {
                throw HomeError.busy("Something changed since you looked: a record, the request or your role. Look at the check again.")
            }
            let check = RequestCheck(id: UUID(), request: found.id, by: account.id, question: preview.question, records: preview.records,
                                     deadline: preview.deadline, state: .running, result: nil, reason: "", created: now, finished: nil)
            try chats.addCheck(check)
            let person = account.id
            do {
                try await self.specialists.start(check.id) { [self] in await self.runCheck(check, for: person, clock: { Date() }) }
            } catch {
                _ = try? chats.endCheck(check.id) { $0.state = .cancelled; $0.reason = "Another check was running."; $0.finished = now }
                throw error
            }
            return try Self.json(try await self.checkViews(of: found.id, in: chats, now: now))
        }
        router.get("/api/requests/:id/checks") { request, context in
            let account = try self.requester(request), chats = try self.store.chats(of: account)
            let found = try chats.request(try Self.id(context))
            return try Self.json(try await self.checkViews(of: found.id, in: chats, now: Date()))
        }
        // Stops it. An answer that comes later is set aside.
        router.delete("/api/requests/:id/checks/:check") { request, context in
            let account = try self.requester(request), chats = try self.store.chats(of: account), now = Date()
            let found = try chats.request(try Self.id(context))
            guard let id = context.parameters.get("check").flatMap(UUID.init(uuidString:)), try chats.checks(of: found.id).contains(where: { $0.id == id }) else {
                throw HomeError.missing("This check is gone.")
            }
            await self.specialists.cancel(id)
            _ = try chats.endCheck(id) { $0.state = .cancelled; $0.reason = "You cancelled it."; $0.finished = now }
            return try Self.json(try await self.checkViews(of: found.id, in: chats, now: now))
        }
    }
}
