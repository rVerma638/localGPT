import ChatCore
import Foundation

enum ReplyEvent: Equatable, Sendable {
    /// Text to add. The first event after connecting carries everything so far.
    case text(String)
    case finished(ChatMessage.State, note: String)
}

/// Runs replies independently of any browser, so closing a tab does not lose one. A page can join at any time.
actor ReplyCenter {
    /// Turns a question into one that carries passages from the chat's files. Only the question itself is saved.
    struct FileQuestion: Sendable {
        let sources: [UUID]
        let gather: @Sendable (_ question: String, _ history: [Message]) throws -> (prompt: String, citations: [Citation])
    }

    static let perPerson = 3
    private static let textLimit = 2 * 1024 * 1024

    private struct Running {
        let person: UUID
        let reply: Int
        let store: ChatStore
        var text = ""
        var usage = TokenUsage()
        var watchers: [UUID: AsyncStream<ReplyEvent>.Continuation] = [:]
        var task: Task<Void, Never>?
        let entry: Int
        let bill: ReplyBill
    }

    private var running: [UUID: Running] = [:]
    /// Questions that were accepted lately, so one that a page sends again isn't sent to the provider again.
    private var accepted: [(person: UUID, id: String, chat: UUID)] = []
    private static let acceptedLimit = 500

    func isRunning(_ chat: UUID) -> Bool { running[chat] != nil }

    /// Saves the question, then sends it once, also when it arrives again with the same `id`. `chat` is created by the caller only after the limits pass.
    func start(_ id: String? = nil, person: UUID, store: ChatStore, chat existing: UUID?, prompt: String, about files: FileQuestion? = nil, client: ProviderClient,
               model: ProviderModel, instructions: String,
               bill: ReplyBill, onTrial: @escaping @Sendable (ProviderModel.Trial) -> Void) throws -> ChatSummary {
        if let id, let earlier = accepted.last(where: { $0.person == person && $0.id == id }) { return try store.chat(earlier.chat) }
        if let existing, running[existing] != nil {
            throw HomeError.busy("Wait for the current reply to finish, or stop it.")
        }
        guard running.values.filter({ $0.person == person }).count < Self.perPerson else {
            throw HomeError.busy("You have \(Self.perPerson) replies in progress. Wait for one to finish.")
        }
        let history = try existing.map { ChatStore.history(try store.messages(in: $0)) } ?? []
        // The passages are found here, so they follow from the same history that is sent.
        let found = try files?.gather(prompt, history)
        let request = try client.replyRequest(model: model, messages: history + [Message(role: "user", text: found?.prompt ?? prompt)],
                                              instructions: instructions)
        // Booked here because stopping a person's replies runs on this actor too, so none can slip in after it.
        let entry = try bill.reserve(request.httpBody?.count ?? 0)
        let chat: ChatSummary, reply: Int
        do {
            chat = try existing.map(store.chat) ?? store.create(provider: client.provider, model: model.id, prompt: prompt, files: files?.sources ?? [])
            reply = try store.begin(prompt, in: chat.id, citations: found?.citations)
        } catch {
            bill.settle(entry, .notServed)
            throw error
        }
        if let id { accepted = accepted.suffix(Self.acceptedLimit - 1) + [(person, id, chat.id)] }
        running[chat.id] = Running(person: person, reply: reply, store: store, entry: entry, bill: bill)
        running[chat.id]?.task = Task {
            var served = false
            do {
                let (status, body, cancel) = try await ProviderTransport.open(request)
                defer { cancel() }
                guard status == 200 else { throw ProviderFailure(status: status) }
                served = true
                var parser = EventParser()
                var ending: String?
                do {
                    reading: for try await chunk in body {
                        for event in try parser.feed(chunk) {
                            for piece in try client.pieces(event) {
                                if case .end(let note) = piece { ending = note } else { try receive(piece, chat: chat.id, reply: reply) }
                            }
                            if client.isLast(event, ended: ending != nil) { break reading }
                        }
                    }
                } catch ProviderFailure.interrupted where ending != nil {
                    // The reply was already complete when the connection dropped.
                }
                try Task.checkCancellation()
                guard let ending else { throw ProviderFailure.interrupted }
                let empty = running[chat.id]?.text.isEmpty != false
                if !empty { onTrial(.answered) }
                finish(chat.id, reply, empty ? .failed : .done, note: empty ? "The model sent an empty reply." : ending)
            } catch {
                let failure = error as? ProviderFailure ?? .interrupted
                if failure == .model { onTrial(.notFound) }
                // A connection that broke before an answer may still have delivered the request.
                finish(chat.id, reply, .failed, note: failure.localizedDescription, served: served || failure == .interrupted)
            }
        }
        return chat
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

    private func finish(_ chat: UUID, _ reply: Int, _ state: ChatMessage.State, note: String, served: Bool = true) {
        guard let job = running[chat], job.reply == reply else { return }
        running[chat] = nil
        job.bill.settle(job.entry, served ? .served(job.usage, bytes: job.text.utf8.count, complete: state == .done) : .notServed)
        var state = state, note = note
        do {
            try job.store.finish(job.reply, text: job.text, state: state, note: note, usage: job.usage)
        } catch {
            (state, note) = (.failed, "This reply couldn’t be saved. Copy it before you leave this page.")
        }
        for watcher in job.watchers.values {
            watcher.yield(.finished(state, note: note))
            watcher.finish()
        }
    }

    func stop(_ chat: UUID) {
        guard let job = running[chat] else { return }
        job.task?.cancel()
        finish(chat, job.reply, .stopped, note: "Stopped. The provider may still charge for this reply.")
    }

    func stopAll(of person: UUID) {
        for (chat, job) in running where job.person == person { stop(chat) }
    }

    func stopAll() {
        for (chat, job) in running {
            job.task?.cancel()
            finish(chat, job.reply, .failed, note: "The server stopped before this reply finished. The provider may still charge for it.")
        }
    }

    /// Nil when no reply is in progress. The saved chat then holds the result.
    func watch(_ chat: UUID) -> AsyncStream<ReplyEvent>? {
        guard let job = running[chat] else { return nil }
        let id = UUID()
        let (stream, output) = AsyncStream<ReplyEvent>.makeStream()
        output.onTermination = { _ in Task { await self.leave(chat, id) } }
        output.yield(.text(job.text))
        running[chat]?.watchers[id] = output
        return stream
    }

    private func leave(_ chat: UUID, _ watcher: UUID) { running[chat]?.watchers[watcher] = nil }
}
