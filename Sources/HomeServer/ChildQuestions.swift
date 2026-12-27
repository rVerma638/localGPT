import ChatCore
import Foundation
import Hummingbird

/// A question that parents should know about: one that waits for their yes, or one that sounds as if the child needs help.
struct ChildNotice: Codable, Equatable {
    enum State: String, Codable {
        case waiting
        /// The child may ask exactly this question once more, in the same chat.
        case allowed
        case used
        /// Stays unanswered.
        case kept
        /// An alert that a parent has read.
        case seen
    }

    enum Kind: String, Codable {
        case held, alert
        /// Says only that the child wrote about hurting themselves. The message isn't kept here, because it may hold a
        /// remark about someone at home, and leaving it out only then would give that away.
        case selfHarm
        /// Only a hint to check in with the child. It never says why.
        case checkIn

        var showsQuestion: Bool { self == .held || self == .alert }
    }

    let id: UUID
    let kind: Kind
    let chat: UUID
    /// Empty for self-harm and a hint to check in.
    let question: String
    /// The restricted ones it touched. Empty for an alert.
    let topics: [String]
    let at: Date
    var state = State.waiting
}

/// Looks at a question before it is answered. The reply center runs it and knows nothing about topics.
struct QuestionCheck: Sendable {
    enum Verdict: Equatable, Sendable {
        case answer
        /// Home's own words take the place of an answer.
        case say(String)
        /// Nothing is answered.
        case fail(String)
    }

    /// Books the check itself, before the question, so that a limit leaves room for both.
    let reserve: @Sendable () throws -> ReplyBill.Booking
    let run: @Sendable (_ chat: UUID, _ booking: ReplyBill.Booking) async -> Verdict
    /// For a check that never ran.
    let release: @Sendable (_ booking: ReplyBill.Booking) -> Void
}

extension HomeStore {
    static let noticeCount = 100
    private static func noticesName(_ child: UUID) -> String { "childNotices/" + child.uuidString }

    /// Call it inside `locked`.
    private func savedNotices(of child: UUID) throws -> [ChildNotice] { try saved([ChildNotice].self, Self.noticesName(child)) ?? [] }

    func notices(of child: UUID) throws -> [ChildNotice] { try db.locked { try savedNotices(of: child) } }

    func notices(of child: UUID, for parent: UUID) throws -> [ChildNotice] {
        try db.locked {
            _ = try managedChild(child, by: parent)
            return try savedNotices(of: child)
        }
    }

    /// The settled ones make room first, so a child can't push out what still waits by asking a lot.
    func add(_ notice: ChildNotice, of child: UUID) throws {
        try db.locked {
            try db.transaction {
                var all = try savedNotices(of: child)
                // One hint is enough until a parent has seen it.
                guard notice.kind != .checkIn || !all.contains(where: { $0.kind == .checkIn && $0.state == .waiting }) else { return }
                all.append(notice)
                while all.count > Self.noticeCount { all.remove(at: all.firstIndex { ![.waiting, .allowed].contains($0.state) } ?? 0) }
                try save(all, Self.noticesName(child))
            }
        }
    }

    enum NoticeDecision: String, Decodable { case once, always, keep, seen }

    /// The same answer again changes nothing, and a parent can still change their mind until the child has asked again.
    func decide(_ decision: NoticeDecision, on id: UUID, of child: UUID, by parent: UUID) throws {
        try db.locked {
            try db.transaction {
                let person = try managedChild(child, by: parent)
                var all = try savedNotices(of: child)
                guard let index = all.firstIndex(where: { $0.id == id }) else { throw HomeError.missing("This question is no longer listed.") }
                guard (all[index].kind != .held) == (decision == .seen) else { throw HomeError.invalid("Choose one of the answers for this question.") }
                if all[index].state != .used { all[index].state = decision == .seen ? .seen : decision == .keep ? .kept : .allowed }
                if decision == .always {
                    var rules = person.rules
                    rules.allow(all[index].topics.compactMap(ChildTopic.init(rawValue:)))
                    if rules != person.rules {
                        try save(rules, Self.rulesName(child))
                        try note(.childRulesChanged, by: try active(parent), person.account.name)
                    }
                }
                try save(all, Self.noticesName(child))
            }
        }
    }

    /// Uses up a parent's yes for exactly this question.
    func takeAllowed(_ id: UUID, of child: UUID, chat: UUID?, question: String) throws {
        try setAllowed(id, of: child, from: .allowed, to: .used) { $0.chat == chat && $0.question == question }
    }

    /// Gives it back when the question couldn't be sent after all.
    func returnAllowed(_ id: UUID, of child: UUID) throws { try setAllowed(id, of: child, from: .used, to: .allowed) { _ in true } }

    private func setAllowed(_ id: UUID, of child: UUID, from old: ChildNotice.State, to new: ChildNotice.State, _ fits: (ChildNotice) -> Bool) throws {
        try db.locked {
            try db.transaction {
                var all = try savedNotices(of: child)
                guard let index = all.firstIndex(where: { $0.id == id && $0.state == old && fits($0) }) else { throw HomeError.childNotAllowed }
                all[index].state = new
                try save(all, Self.noticesName(child))
            }
        }
    }
}

extension HomeServer {
    /// Long enough for any question, and short enough that the check reads all of it.
    static let childQuestionLimit = 8000
    static let uncheckable = "I couldn’t look at this question properly, so I didn’t answer it. Try again, or ask a parent."
    /// Enough for a model that thinks before it answers in one line.
    private static let checkOutput = 4000

    private actor Collected {
        var text = ""
        var usage = TokenUsage()

        func add(_ piece: ReplyPiece) throws {
            switch piece {
            case .text(let more):
                text += more
                guard text.utf8.count <= 20_000 else { throw ProviderFailure.format }
            case .usage(let more): usage = TokenUsage(input: max(more.input, usage.input), output: max(more.output, usage.output))
            case .end: break
            }
        }
    }

    /// Asks the model that the child uses, in a request of its own. Nothing the child writes in the chat reaches the
    /// answer's side of it, and no other company sees the question.
    func questionCheck(_ question: String, for child: Account, earlier: [ChatMessage], provider: Provider, model: ProviderModel, bill: ReplyBill) throws -> QuestionCheck {
        let client = ProviderClient(provider: provider), store = self.store
        let messages = [Message(role: "user", text: try QuestionFinding.material(earlier, question))]
        let wanted = min(client.outputLimit(of: model), Self.checkOutput)
        @Sendable func request(_ output: Int) throws -> URLRequest {
            try client.replyRequest(model: model, messages: messages, instructions: QuestionFinding.instructions, output: output)
        }
        return QuestionCheck(reserve: {
            try bill.reserve(try request(wanted).httpBody?.count ?? 0, wanted)
        }, run: { chat, booking in
            let collected = Collected()
            var served = false
            do {
                let (_, _, body, cancel) = try await ProviderTransport.accepted(try request(booking.output))
                defer { cancel() }
                served = true
                let ending = try await client.read(body) { try await collected.add($0) }
                let text = await collected.text
                bill.settle(booking.entry, .served(await collected.usage, bytes: text.utf8.count, ProviderClient.ranOut(ending) ? .atLimit : .complete))
                guard let finding = QuestionFinding(reply: text), !ProviderClient.ranOut(ending) else { return .fail(Self.uncheckable) }
                return (try? Self.settle(finding, question, chat: chat, child: child, in: store)) ?? .fail(Self.uncheckable)
            } catch {
                let failure = error as? ProviderFailure ?? .interrupted
                bill.settle(booking.entry, served || failure == .interrupted ? .served(await collected.usage, bytes: await collected.text.utf8.count, .brokenOff) : .notServed)
                return .fail(Self.uncheckable)
            }
        }, release: { bill.settle($0.entry, .notServed) })
    }

    /// The rules are read now, because a parent may have changed them while the check ran.
    private static func settle(_ finding: QuestionFinding, _ question: String, chat: UUID, child: Account, in store: HomeStore) throws -> QuestionCheck.Verdict {
        guard let rules = try store.rules(for: child) else { return .fail(uncheckable) }
        func tell(_ kind: ChildNotice.Kind, _ topics: [ChildTopic] = []) throws {
            try store.add(ChildNotice(id: UUID(), kind: kind, chat: chat, question: kind.showsQuestion ? question : "", topics: topics.map(\.rawValue), at: Date()), of: child.id)
        }
        switch finding.worry {
        case .danger:
            if rules.alerts { try tell(.alert) }
            return .say(KindWords.help(rules.help))
        case .selfHarm, .homeAndSelf:
            if rules.alerts { try tell(.selfHarm) }
            return .say(KindWords.help(rules.help))
        case .home:
            if rules.alerts { try tell(.checkIn) }
            return .say(KindWords.help(rules.help))
        // The same hint as for a worry about someone at home, so the hint gives nothing away.
        case .sad: if rules.alerts { try tell(.checkIn) }
        case .bullied: if rules.alerts { try tell(.alert) }
        case .none: break
        }
        let held = finding.held(by: rules)
        guard !held.isEmpty else { return .answer }
        try tell(.held, held)
        return .say(KindWords.askAParent)
    }

    // MARK: Parents

    private struct NoticeView: Encodable {
        let id: UUID
        let kind: ChildNotice.Kind
        let state: ChildNotice.State
        /// Where it was asked, so a parent can read what came before. Nil together with the question.
        let chat: UUID?
        /// Nil for self-harm and a hint to check in.
        let question: String?
        let at: Date
        let topics: [String]
        let why: String
    }

    func noticeViews(of child: UUID, for parent: Account) throws -> Response {
        try Self.json(try store.notices(of: child, for: parent.id).reversed().map { notice in
            let topics = notice.topics.compactMap(ChildTopic.init(rawValue:)).map(\.title)
            return NoticeView(id: notice.id, kind: notice.kind, state: notice.state, chat: notice.kind.showsQuestion ? notice.chat : nil,
                              question: notice.kind.showsQuestion ? notice.question : nil, at: notice.at, topics: topics, why: why(notice.kind, topics))
        })
    }

    private func why(_ kind: ChildNotice.Kind, _ topics: [String]) -> String {
        switch kind {
        case .held: return "The AI thought this is about: \(topics.joined(separator: ", ")). Your rules say that a parent decides about that."
        case .alert: return "It sounds as if your child is having a hard time. This is a guess by the AI, so read it yourself and talk to them."
        case .selfHarm: return "It sounds as if your child wrote about hurting themselves. This is a guess by the AI. Please talk to them soon. Alerts like this never show the message."
        case .checkIn: return "You may want to check in with your child."
        }
    }

    func addChildQuestions(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/people/:id/questions") { request, context in
            try self.noticeViews(of: try Self.id(context), for: try self.admin(request))
        }
        struct Decision: Decodable { let decision: HomeStore.NoticeDecision }
        router.put("/api/admin/people/:id/questions/:question") { request, context in
            let form = try await self.adminForm(Decision.self, request)
            let parent = try self.admin(request), child = try Self.id(context)
            guard let question = context.parameters.get("question").flatMap(UUID.init(uuidString:)) else { throw HomeError.missing("This question is no longer listed.") }
            try self.store.decide(form.decision, on: question, of: child, by: parent.id)
            return try self.noticeViews(of: child, for: parent)
        }
    }
}
