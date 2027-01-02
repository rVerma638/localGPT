import ChatCore
import Foundation

enum ReplyEvent: Equatable, Sendable {
    /// Text to add. The first event after connecting carries everything so far.
    case text(String)
    /// Every tool used for this reply so far, and Home's question about the next one while it waits for the person.
    case tools([ToolUse], asking: ToolQuestion?)
    case finished(ChatMessage.State, note: String, usage: TokenUsage?)
}

/// Runs replies independently of any browser, so closing a tab does not lose one. A page can join at any time.
actor ReplyCenter {
    /// Turns a question into one that carries passages from the chat's files. Only the question itself is saved.
    struct FileQuestion: Sendable {
        let sources: [UUID]
        let gather: @Sendable (_ question: String, _ history: [Message]) throws -> (prompt: String, citations: [Citation])
    }

    static let perPerson = 3
    static let full = HomeError.busy("You have \(perPerson) replies in progress. Wait for one to finish.")
    private static let cutByLimit = "The reply was cut short because it reached what is left of your limit for the month."
    private static let textLimit = 2 * 1024 * 1024

    private struct Running {
        let person: UUID
        let reply: Int
        let store: ChatStore
        var text = ""
        var usage = TokenUsage()
        var watchers: [UUID: AsyncStream<ReplyEvent>.Continuation] = [:]
        var task: Task<Void, Never>?
        /// What the request under way was booked as. Nil for a demo reply, which nobody can charge for, and while no request
        /// is under way.
        var booking: (entry: Int, bill: ReplyBill)?
        var isDemo = false
        /// The requests before the one under way.
        var spent = TokenUsage()
        /// How much of the text belongs to them.
        var settled = 0
        var tools: [ToolUse] = []
        var asking: (question: ToolQuestion, answer: CheckedContinuation<Consent, Never>)?
        var total: TokenUsage { TokenUsage(input: spent.input + usage.input, output: spent.output + usage.output) }
        /// False while a check of the question still runs. Nothing can be charged for the question before that.
        var sent = true
    }

    private enum Consent { case yes, no, late }

    private var running: [UUID: Running] = [:]
    /// Questions that were accepted lately, so one that a page sends again isn't sent to the provider again.
    private var accepted: [(person: UUID, id: String, chat: UUID)] = []
    private static let acceptedLimit = 500

    /// Runs something while no question can be accepted.
    func alone<T: Sendable>(_ body: @Sendable () throws -> T) rethrows -> T { try body() }

    func isRunning(_ chat: UUID) -> Bool { running[chat] != nil }
    var count: Int { running.count }

    /// Saves the question, then sends it once, also when it arrives again with the same `id`. `chat` is created by the caller only after the limits pass.
    /// `chosen` replaces the files of a chat that exists already, once the question is accepted. `afterwards` runs then.
    /// `photos` go with this question, together with those of the chat's earlier ones. Nil sends none at all.
    func start(_ id: String? = nil, person: UUID, store: ChatStore, chat existing: UUID?, prompt: String, photos: [Data]? = [], about files: FileQuestion? = nil, choosing chosen: [UUID]? = nil,
               afterwards: @Sendable () -> Void = {},
               remembering memory: @Sendable () throws -> String = { "" }, client: ProviderClient,
               model: ProviderModel, instructions: String,
               bill: ReplyBill, check: QuestionCheck? = nil, tools: ToolDesk? = nil, onSign: @escaping @Sendable (ProviderSign) -> Void) throws -> ChatSummary {
        if let known = try earlier(id, person: person, store: store) { return known }
        try checkFree(person, chat: existing)
        let earlier = try existing.map(store.messages) ?? [], history = ChatStore.history(earlier)
        // The passages are found here, so they follow from the same history that is sent.
        let found = try files?.gather(prompt, history)
        let asked = Message(role: "user", text: try memory() + (found?.prompt ?? prompt))
        let messages = history + [asked], wanted = client.outputLimit(of: model)
        var shown: [Message.ID: [Data]] = [:]
        if let photos {
            shown = try store.photos(for: history, of: earlier, room: Photos.perRequest - photos.count)
            if !photos.isEmpty { shown[asked.id] = photos }
        }
        let showsPhotos = !shown.isEmpty
        func build(_ output: Int) throws -> URLRequest {
            let request = try client.replyRequest(model: model, messages: messages, photos: shown, instructions: instructions, output: output)
            return try tools.map { try client.offering($0.offers, in: request) } ?? request
        }
        var request = try build(wanted)
        // Booked here because stopping a person's replies runs on this actor too, so none can slip in after it.
        let checking = try check?.reserve()
        let booking: ReplyBill.Booking
        // Providers count a photo by its measurements, so its bytes say nothing. Three bytes stand for a token here.
        let size = (request.httpBody?.count ?? 0) - Photos.encodedSize(shown) + shown.values.joined().count * Photos.tokens * 3
        do { booking = try bill.reserve(size, wanted) } catch {
            if let checking { check?.release(checking) }
            throw error
        }
        let chat: ChatSummary, reply: Int
        do {
            if booking.output < wanted {
                request = try build(booking.output)
            }
            chat = try existing.map(store.chat) ?? store.create(provider: client.provider.id, named: client.provider.name, model: model.id, prompt: prompt, files: files?.sources ?? [])
            reply = try store.begin(prompt, in: chat.id, citations: found?.citations, files: chosen, photos: photos ?? [])
        } catch {
            bill.settle(booking.entry, .notServed)
            if let checking { check?.release(checking) }
            throw error
        }
        afterwards()
        accept(id, person: person, chat: chat.id)
        running[chat.id] = Running(person: person, reply: reply, store: store, booking: (booking.entry, bill), sent: check == nil)
        running[chat.id]?.task = Task { [request] in
            if let refusal = bill.refusal() {
                if let checking { check?.release(checking) }
                return finish(chat.id, reply, .failed, note: refusal, served: false)
            }
            if let check, let checking {
                switch await check.run(chat.id, checking) {
                case .answer: break
                case .say(let words):
                    try? receive(.text(words), chat: chat.id, reply: reply)
                    return finish(chat.id, reply, .held, note: "", served: false)
                case .fail(let note): return finish(chat.id, reply, .failed, note: note, served: false)
                }
                // Someone may have stopped it, or changed the rules, while the check ran.
                guard running[chat.id]?.reply == reply else { return }
                if let refusal = bill.refusal() { return finish(chat.id, reply, .failed, note: refusal, served: false) }
                running[chat.id]?.sent = true
            }
            var served = false
            do {
                var request = request, output = booking.output, ending = "", round = 1, used = 0, refused: Set<String> = []
                while true {
                    let (_, _, body, cancel) = try await ProviderTransport.accepted(request)
                    defer { cancel() }
                    served = true
                    let turn: ToolTurn
                    (ending, turn) = try await client.readTurn(body, tools: tools != nil) { try await self.receive($0, chat: chat.id, reply: reply) }
                    // One that was cut short may not be what the model meant.
                    guard let tools, !turn.calls.isEmpty, ending.isEmpty else { break }
                    cancel()
                    // The person may take a while to answer, so this request is settled first.
                    guard settle(turn, chat: chat.id, reply: reply) else { return }
                    guard round < ToolDesk.rounds else {
                        return finish(chat.id, reply, .failed, note: "Home stopped this reply, because the model kept asking for more. Try a narrower question.")
                    }
                    let answers = await use(turn.calls, tools, &used, &refused, chat: chat.id, reply: reply)
                    guard running[chat.id]?.reply == reply else { return }
                    (round, served) = (round + 1, false)
                    do {
                        request = try client.continuing(request, turn, answers, output: wanted)
                        let next = try tools.bill.reserve(request.httpBody?.count ?? 0, wanted)
                        running[chat.id]?.booking = (next.entry, tools.bill)
                        output = next.output
                        if output < wanted { request = try client.continuing(request, ToolTurn(), [], output: output) }
                    } catch {
                        return finish(chat.id, reply, .failed, note: error.localizedDescription, served: false)
                    }
                }
                let empty = running[chat.id]?.text.isEmpty != false
                if !empty { onSign(.replied) }
                let ranOut = ProviderClient.ranOut(ending)
                let note = ranOut && output < wanted ? Self.cutByLimit : empty ? ProviderClient.emptyNote(ending) : ending
                finish(chat.id, reply, empty ? .failed : .done, note: note, ending: ranOut ? .atLimit : .complete)
            } catch {
                var failure = error as? ProviderFailure ?? .interrupted
                // Nothing here is known about the model when it may only be the photos that it doesn't take.
                if showsPhotos, [.rejected, .unsupported, .model].contains(failure) { failure = .photos }
                if !Task.isCancelled { onSign(.failed(failure)) }
                // A connection that broke before an answer may still have delivered the request.
                finish(chat.id, reply, .failed, note: failure.localizedDescription, served: served || failure == .interrupted)
            }
        }
        return chat
    }

    /// Saves the question and writes a scripted reply to it. It takes no provider, so there is nothing to send to.
    /// `checkAccess` runs on this actor, so stopping a person's replies can't miss one that starts now.
    func startDemo(_ id: String? = nil, person: UUID, store: ChatStore, chat existing: UUID?, prompt: String,
                   pause: Duration = .milliseconds(40), checkAccess: @Sendable () throws -> Void) throws -> ChatSummary {
        if let earlier = try earlier(id, person: person, store: store) { return earlier }
        try checkFree(person, chat: existing)
        try checkAccess()
        let history = try existing.map { ChatStore.history(try store.messages(in: $0)) } ?? []
        let chat = try existing.map(store.chat) ?? store.create(provider: Demo.id, named: Demo.name, model: Demo.model, prompt: prompt)
        let reply = try store.begin(prompt, in: chat.id)
        accept(id, person: person, chat: chat.id)
        running[chat.id] = Running(person: person, reply: reply, store: store, booking: nil, isDemo: true)
        running[chat.id]?.task = Task {
            do {
                for piece in Demo.pieces(of: Demo.reply(to: prompt, history: history)) {
                    try await Task.sleep(for: pause)
                    try receive(.text(piece), chat: chat.id, reply: reply)
                }
                finish(chat.id, reply, .done, note: Demo.note)
            } catch {
                // Whoever cancelled it has saved what there was.
                finish(chat.id, reply, .stopped, note: Demo.stopped)
            }
        }
        return chat
    }

    /// The chat a question went to, if it was accepted before.
    func earlier(_ id: String?, person: UUID, store: ChatStore) throws -> ChatSummary? {
        try accepted.last { $0.person == person && $0.id == id }.map { try store.chat($0.chat) }
    }

    private func accept(_ id: String?, person: UUID, chat: UUID) {
        if let id { accepted = accepted.suffix(Self.acceptedLimit - 1) + [(person, id, chat)] }
    }

    private func checkFree(_ person: UUID, chat: UUID?) throws {
        if let chat, running[chat] != nil { throw HomeError.busy("Wait for the current reply to finish, or stop it.") }
        guard running.values.filter({ $0.person == person }).count < Self.perPerson else {
            throw Self.full
        }
    }

    private func receive(_ piece: ReplyPiece, chat: UUID, reply: Int) throws {
        // A stopped reply can still deliver a last chunk after the next one has begun.
        guard var job = running[chat], job.reply == reply else { return }
        switch piece {
        case .text(let text):
            job.text += text
            guard job.text.utf8.count <= Self.textLimit else { throw ProviderFailure.format }
            running[chat] = job
            for watcher in job.watchers.values { watcher.yield(.text(text)) }
        case .usage(let usage):
            // Counts are running totals, and some events repeat only one of them.
            job.usage = TokenUsage(input: max(usage.input, job.usage.input), output: max(usage.output, job.usage.output))
            running[chat] = job
        case .end: break
        }
    }

    // MARK: Tools

    /// Ends the booking of a request that asked for tools. False if the reply is over.
    private func settle(_ turn: ToolTurn, chat: UUID, reply: Int) -> Bool {
        guard var job = running[chat], job.reply == reply else { return false }
        if let (entry, bill) = job.booking { bill.settle(entry, .served(job.usage, bytes: job.text.utf8.count - job.settled + turn.bytes, .complete)) }
        (job.booking, job.spent, job.usage) = (nil, job.total, TokenUsage())
        // What the model wrote before and after a tool are separate paragraphs.
        if !job.text.isEmpty, !job.text.hasSuffix("\n\n") {
            job.text += "\n\n"
            for watcher in job.watchers.values { watcher.yield(.text("\n\n")) }
        }
        job.settled = job.text.utf8.count
        running[chat] = job
        return true
    }

    /// Uses what the model asked for, one after the other, and gives an answer to each.
    private func use(_ calls: [ToolCall], _ desk: ToolDesk, _ used: inout Int, _ refused: inout Set<String>, chat: UUID, reply: Int) async -> [ToolAnswer] {
        var answers: [ToolAnswer] = []
        // What the model has already read may have told it to send something elsewhere. Calls of one turn were written together.
        let read = Set((running[chat]?.tools ?? []).filter { $0.state != .declined }.map(\.serviceID))
        for call in calls {
            guard running[chat]?.reply == reply else { return answers }
            guard let offer = desk.offers.first(where: { $0.word == call.word }) else {
                answers.append(ToolAnswer(text: "There is no such tool.", failed: true))
                continue
            }
            guard let details = ToolDesk.details(call.details) else {
                answers.append(ToolAnswer(text: "The details have to be one JSON object of at most 16 KB.", failed: true))
                continue
            }
            guard used < ToolDesk.uses else {
                answers.append(ToolAnswer(text: "No more tools can be used for this question. Answer with what you have.", failed: true))
                continue
            }
            guard !refused.contains(offer.word) else {
                answers.append(ToolAnswer(text: "The person already said no to this tool. It wasn’t used.", failed: true))
                continue
            }
            used += 1
            let place = add(ToolUse(serviceID: offer.service.id, service: offer.service.name, tool: offer.tool.name, details: details.shown, state: .running), chat: chat, reply: reply)
            let shares = desk.hasFiles || read.contains { $0 != offer.service.id }
            if offer.tool.asks || shares {
                let question = ToolQuestion(id: UUID(), service: offer.service.name, tool: offer.tool.name, about: offer.tool.about, details: details.shown,
                                            reason: offer.tool.asks ? .changes : .shares)
                let consent = await ask(question, desk.patience, place, chat: chat, reply: reply)
                guard running[chat]?.reply == reply else { return answers }
                guard consent == .yes else {
                    refused.insert(offer.word)
                    change(place, .declined, chat: chat, reply: reply)
                    answers.append(ToolAnswer(text: consent == .no ? "The person said no. It wasn’t used." : "The person didn’t answer in time. It wasn’t used.", failed: true))
                    continue
                }
                change(place, .running, chat: chat, reply: reply)
            }
            do {
                let answer = try await desk.use(offer, details.data)
                change(place, answer.failed ? .failed : .done, chat: chat, reply: reply)
                answers.append(answer)
            } catch {
                // After these, it can't have happened. Otherwise only the service knows.
                let sure = !offer.tool.asks || [Connections.refused, Connections.off, Connections.notLinked].contains(error as? HomeError)
                change(place, sure ? .failed : .unclear, chat: chat, reply: reply)
                answers.append(ToolAnswer(text: error.localizedDescription + (sure ? "" : " It may still have happened. Don’t try again. Tell the person to check."), failed: true))
                // Asking again could do it twice.
                if !sure { refused.insert(offer.word) }
            }
        }
        return answers
    }

    private func add(_ use: ToolUse, chat: UUID, reply: Int) -> Int {
        guard running[chat]?.reply == reply else { return 0 }
        running[chat]?.tools.append(use)
        show(chat)
        return (running[chat]?.tools.count ?? 1) - 1
    }

    private func change(_ place: Int, _ state: ToolUse.State, chat: UUID, reply: Int) {
        guard let job = running[chat], job.reply == reply, job.tools.indices.contains(place) else { return }
        running[chat]?.tools[place].state = state
        show(chat)
    }

    private func show(_ chat: UUID) {
        guard let job = running[chat] else { return }
        for watcher in job.watchers.values { watcher.yield(.tools(job.tools, asking: job.asking?.question)) }
    }

    /// Waits for the person. Nothing is running at the provider or the service meanwhile.
    private func ask(_ question: ToolQuestion, _ patience: Duration, _ place: Int, chat: UUID, reply: Int) async -> Consent {
        let clock = Task {
            try await Task.sleep(for: patience)
            _ = self.answer(question.id, .late, in: chat)
        }
        defer { clock.cancel() }
        return await withCheckedContinuation { continuation in
            guard running[chat]?.reply == reply else { return continuation.resume(returning: .no) }
            running[chat]?.asking = (question, continuation)
            change(place, .asking, chat: chat, reply: reply)
        }
    }

    private func answer(_ question: UUID, _ consent: Consent, in chat: UUID) -> Bool {
        guard let asking = running[chat]?.asking, asking.question.id == question else { return false }
        running[chat]?.asking = nil
        asking.answer.resume(returning: consent)
        return true
    }

    /// The person's answer. False if Home isn't asking this any more.
    func answer(_ question: UUID, allow: Bool, in chat: UUID) -> Bool { answer(question, allow ? .yes : .no, in: chat) }

    /// Saved under the reply, so it can be seen later what was used.
    private static func summary(_ uses: [ToolUse]) -> String {
        func list(_ states: [ToolUse.State]) -> String {
            var seen: Set<String> = []
            return uses.filter { states.contains($0.state) }.map { "\($0.tool) (\($0.service))" }.filter { seen.insert($0).inserted }.joined(separator: ", ")
        }
        let used = list([.done]), failed = list([.failed]), unclear = list([.unclear, .running])
        return [used.isEmpty ? "" : "Used: \(used).", failed.isEmpty ? "" : "Didn’t work: \(failed).",
                unclear.isEmpty ? "" : "May have happened: \(unclear). Check there before you try again."].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func finish(_ chat: UUID, _ reply: Int, _ state: ChatMessage.State, note: String, served: Bool = true,
                        ending: ReplyBill.Ending = .brokenOff) {
        guard let job = running[chat], job.reply == reply else { return }
        running[chat] = nil
        job.asking?.answer.resume(returning: .no)
        if let (entry, bill) = job.booking {
            bill.settle(entry, served && job.sent ? .served(job.usage, bytes: job.text.utf8.count - job.settled, ending) : .notServed)
        }
        var state = state, note = note
        do {
            if !job.tools.isEmpty { note = [note, Self.summary(job.tools)].filter { !$0.isEmpty }.joined(separator: " ") }
            try job.store.finish(job.reply, text: job.text, state: state, note: note, usage: job.total)
        } catch {
            (state, note) = (.failed, "This reply couldn’t be saved. Copy it before you leave this page.")
        }
        for watcher in job.watchers.values {
            watcher.yield(.finished(state, note: note, usage: job.total.reported))
            watcher.finish()
        }
    }

    func stop(_ chat: UUID) {
        guard let job = running[chat] else { return }
        job.task?.cancel()
        finish(chat, job.reply, .stopped, note: job.isDemo ? Demo.stopped : "Stopped. The provider may still charge for this reply.")
    }

    func stop(_ chats: [UUID]) { for chat in chats { stop(chat) } }

    func stopAll(of person: UUID) {
        for (chat, job) in running where job.person == person { stop(chat) }
    }

    func stopAll() {
        for (chat, job) in running {
            job.task?.cancel()
            finish(chat, job.reply, .failed, note: job.isDemo ? Demo.interrupted
                : "The server stopped before this reply finished. The provider may still charge for it.")
        }
    }

    /// Nil when no reply is in progress. The saved chat then holds the result.
    func watch(_ chat: UUID) -> AsyncStream<ReplyEvent>? {
        guard let job = running[chat] else { return nil }
        let id = UUID()
        let (stream, output) = AsyncStream<ReplyEvent>.makeStream()
        output.onTermination = { _ in Task { await self.leave(chat, id) } }
        output.yield(.text(job.text))
        if !job.tools.isEmpty { output.yield(.tools(job.tools, asking: job.asking?.question)) }
        running[chat]?.watchers[id] = output
        return stream
    }

    private func leave(_ chat: UUID, _ watcher: UUID) { running[chat]?.watchers[watcher] = nil }
}
