import ChatCore
import Foundation

enum ReplyEvent: Equatable, Sendable {
    /// Text to add. The first event after connecting carries everything so far.
    case text(String)
    /// Home searches the web, or has, before the model answers.
    case web(WebFindings)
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
        var web: WebFindings?
        var usage = TokenUsage()
        var watchers: [UUID: AsyncStream<ReplyEvent>.Continuation] = [:]
        var task: Task<Void, Never>?
        /// Nil for a demo reply, which nobody can charge for.
        let booking: (entry: Int, bill: ReplyBill)?
        /// False while a check of the question or a search still runs. Nothing can be charged for the question before that.
        var sent = true
    }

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
               bill: ReplyBill, check: QuestionCheck? = nil, web: WebLookup? = nil, onSign: @escaping @Sendable (ProviderSign) -> Void) throws -> ChatSummary {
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
        var request = try client.replyRequest(model: model, messages: messages, photos: shown, instructions: instructions, output: wanted)
        // Booked here because stopping a person's replies runs on this actor too, so none can slip in after it.
        let checking = try check?.reserve()
        let booking: ReplyBill.Booking
        // Providers count a photo by its measurements, so its bytes say nothing. Three bytes stand for a token here.
        let size = (request.httpBody?.count ?? 0) - Photos.encodedSize(shown) + shown.values.joined().count * Photos.tokens * 3 + (web == nil ? 0 : WebSearch.promptLimit)
        do { booking = try bill.reserve(size, wanted) } catch {
            if let checking { check?.release(checking) }
            throw error
        }
        // After the question itself, so a limit with little left goes to the answer.
        let looking = try? web?.reserve()
        func giveBack() {
            if let checking { check?.release(checking) }
            if let looking { web?.release(looking) }
        }
        let chat: ChatSummary, reply: Int
        do {
            if booking.output < wanted {
                request = try client.replyRequest(model: model, messages: messages, photos: shown, instructions: instructions, output: booking.output)
            }
            chat = try existing.map(store.chat) ?? store.create(provider: client.provider.id, named: client.provider.name, model: model.id, prompt: prompt, files: files?.sources ?? [])
            reply = try store.begin(prompt, in: chat.id, citations: found?.citations, files: chosen, photos: photos ?? [])
        } catch {
            bill.settle(booking.entry, .notServed)
            giveBack()
            throw error
        }
        afterwards()
        accept(id, person: person, chat: chat.id)
        running[chat.id] = Running(person: person, reply: reply, store: store, booking: (booking.entry, bill), sent: check == nil && looking == nil)
        running[chat.id]?.task = Task { [request, shown] in
            var request = request
            if let refusal = bill.refusal() {
                giveBack()
                return finish(chat.id, reply, .failed, note: refusal, served: false)
            }
            if let check, let checking {
                let verdict = await check.run(chat.id, checking)
                // Nobody searches for a question that isn't answered.
                if verdict != .answer, let looking { web?.release(looking) }
                switch verdict {
                case .answer: break
                case .say(let words):
                    try? receive(.text(words), chat: chat.id, reply: reply)
                    return finish(chat.id, reply, .held, note: "", served: false)
                case .fail(let note): return finish(chat.id, reply, .failed, note: note, served: false)
                }
                // Someone may have stopped it, or changed the rules, while the check ran.
                guard running[chat.id]?.reply == reply else {
                    if verdict == .answer, let looking { web?.release(looking) }
                    return
                }
                if let refusal = bill.refusal() {
                    if let looking { web?.release(looking) }
                    return finish(chat.id, reply, .failed, note: refusal, served: false)
                }
            }
            if let web, let looking {
                let result = await web.run(looking) { await self.show($0, chat: chat.id, reply: reply) }
                guard running[chat.id]?.reply == reply else { return }
                if let refusal = bill.refusal() { return finish(chat.id, reply, .failed, note: refusal, served: false) }
                if let result, let text = try? result.add(asked.text) {
                    let fuller = Message(role: "user", text: text)
                    var shown = shown
                    shown[fuller.id] = shown.removeValue(forKey: asked.id)
                    if let more = try? client.replyRequest(model: model, messages: history + [fuller], photos: shown, instructions: instructions, output: booking.output) {
                        request = more
                        show(result.found, chat: chat.id, reply: reply)
                    }
                }
            }
            // Only after a wait above, which made sure that this is still the same reply.
            if check != nil || looking != nil { running[chat.id]?.sent = true }
            var served = false
            do {
                let (_, _, body, cancel) = try await ProviderTransport.accepted(request)
                defer { cancel() }
                served = true
                let ending = try await client.read(body) { try await self.receive($0, chat: chat.id, reply: reply) }
                let empty = running[chat.id]?.text.isEmpty != false
                if !empty { onSign(.replied) }
                let ranOut = ProviderClient.ranOut(ending)
                let note = ranOut && booking.output < wanted ? Self.cutByLimit : empty ? ProviderClient.emptyNote(ending) : ending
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
        running[chat.id] = Running(person: person, reply: reply, store: store, booking: nil)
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

    private func show(_ web: WebFindings, chat: UUID, reply: Int) {
        guard var job = running[chat], job.reply == reply else { return }
        job.web = web
        running[chat] = job
        for watcher in job.watchers.values { watcher.yield(.web(web)) }
    }

    private func finish(_ chat: UUID, _ reply: Int, _ state: ChatMessage.State, note: String, served: Bool = true,
                        ending: ReplyBill.Ending = .brokenOff) {
        guard let job = running[chat], job.reply == reply else { return }
        running[chat] = nil
        if let (entry, bill) = job.booking {
            bill.settle(entry, served && job.sent ? .served(job.usage, bytes: job.text.utf8.count, ending) : .notServed)
        }
        var state = state, note = note
        do {
            try job.store.finish(job.reply, text: job.text, state: state, note: note, usage: job.usage, web: job.web)
        } catch {
            (state, note) = (.failed, "This reply couldn’t be saved. Copy it before you leave this page.")
        }
        for watcher in job.watchers.values {
            watcher.yield(.finished(state, note: note, usage: job.usage.reported))
            watcher.finish()
        }
    }

    func stop(_ chat: UUID) {
        guard let job = running[chat] else { return }
        job.task?.cancel()
        finish(chat, job.reply, .stopped, note: job.booking == nil ? Demo.stopped : "Stopped. The provider may still charge for this reply.")
    }

    func stop(_ chats: [UUID]) { for chat in chats { stop(chat) } }

    func stopAll(of person: UUID) {
        for (chat, job) in running where job.person == person { stop(chat) }
    }

    func stopAll() {
        for (chat, job) in running {
            job.task?.cancel()
            finish(chat, job.reply, .failed, note: job.booking == nil ? Demo.interrupted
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
        if let web = job.web { output.yield(.web(web)) }
        running[chat]?.watchers[id] = output
        return stream
    }

    private func leave(_ chat: UUID, _ watcher: UUID) { running[chat]?.watchers[watcher] = nil }
}
