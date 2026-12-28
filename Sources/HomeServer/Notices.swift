import Foundation
import Hummingbird

/// A result that Home made by itself and that its person hasn't opened. It points at the result and holds none of it.
struct ResultNotice: Encodable, Equatable {
    enum Kind: String, Codable { case digest, question }

    let kind: Kind
    let id: Int
    let name: String
    let due: Date
    /// The time zone of its schedule, so every list shows the same time.
    let zone: String?
    /// Whether there is a whole result, or a reason why not.
    let done: Bool
    /// The chat to open. Nil for a digest, and when nothing was sent.
    let chat: UUID?
}

/// What someone has opened is kept in their own file, so nobody else can tell.
extension ChatStore {
    struct Opened {
        /// Older results were there before this was kept track of, so they don't count as new.
        var since = Date.distantPast
        var ids: [ResultNotice.Kind: Set<Int>] = [:]

        func has(_ kind: ResultNotice.Kind, _ id: Int) -> Bool { ids[kind]?.contains(id) == true }
    }

    func opened() throws -> Opened {
        try db.locked {
            var found = Opened()
            for (kind, value) in try db.rows("SELECT kind, value FROM opened", read: { ($0.text(0), $0.int(1)) }) {
                if let kind = ResultNotice.Kind(rawValue: kind) { found.ids[kind, default: []].insert(value) }
                else { found.since = Date(timeIntervalSince1970: TimeInterval(value)) }
            }
            return found
        }
    }

    /// `existing` are the results that are still there. Marks for others are cleared away.
    func open(_ results: [(kind: ResultNotice.Kind, id: Int)], existing: [ResultNotice.Kind: Set<Int>]) throws {
        let before = try opened()
        try db.locked {
            try db.transaction {
                for (kind, id) in results { try db.execute("INSERT OR IGNORE INTO opened VALUES (?, ?)", [.text(kind.rawValue), .int(id)]) }
                for (kind, ids) in before.ids {
                    for id in ids.subtracting(existing[kind] ?? []) { try db.execute("DELETE FROM opened WHERE kind = ? AND value = ?", [.text(kind.rawValue), .int(id)]) }
                }
            }
        }
    }
}

extension HomeServer {
    /// Newest first. What someone asked for, tried again or stopped themselves isn't news to them.
    private func notices(for person: Account) throws -> (new: [ResultNotice], existing: [ResultNotice.Kind: Set<Int>]) {
        guard person.role.canChat else { return ([], [:]) }
        let chats = try store.chats(of: person), opened = try chats.opened()
        let digests = try store.runs(of: person.id), questions = try store.taskRuns(of: person.id)
        var new = digests.filter { $0.scheduled && $0.finished >= opened.since && !opened.has(.digest, $0.id) }.map {
            (at: $0.finished, notice: ResultNotice(kind: .digest, id: $0.id, name: $0.name, due: $0.due, zone: $0.zone, done: $0.problem.isEmpty, chat: nil))
        }
        let waiting = questions.filter { $0.started >= opened.since && $0.retryOf == nil && !opened.has(.question, $0.id) }
        if !waiting.isEmpty {
            let known = try self.known(in: chats)
            for run in waiting {
                let end = try outcome(of: run, in: chats, known: known)
                guard ![.running, .deleted, .cancelled, .stopped].contains(end.status) else { continue }
                new.append((run.started, ResultNotice(kind: .question, id: run.id, name: run.name, due: run.due, zone: run.zone, done: end.status == .done, chat: end.chat?.id)))
            }
        }
        return (new.sorted { $0.at > $1.at }.map(\.notice), [.digest: Set(digests.map(\.id)), .question: Set(questions.map(\.id))])
    }

    func addNotices(to router: Router<BasicRequestContext>) {
        router.get("/api/notices") { request, _ in try Self.json(try self.notices(for: try self.account(request)).new) }

        struct Form: Decodable {
            struct Result: Decodable {
                let kind: ResultNotice.Kind
                let id: Int
            }
            /// Named one by one, so a result that arrives meanwhile stays new.
            let results: [Result]
        }
        router.post("/api/notices/opened") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(Form.self, request)
            let person = try self.account(request), (new, existing) = try self.notices(for: person)
            // Only what is new to this person can be marked. Anything else is nobody's business, and changes nothing.
            let results = new.filter { notice in form.results.contains { $0.kind == notice.kind && $0.id == notice.id } }
            if !results.isEmpty { try self.store.chats(of: person).open(results.map { ($0.kind, $0.id) }, existing: existing) }
            return try Self.json(try self.notices(for: person).new)
        }
    }
}
