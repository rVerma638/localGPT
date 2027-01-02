import ChatCore
import Foundation
import Hummingbird

/// Questions that Home asks by itself. Off until an admin turns them on in Features.
extension HomeServer {
    private struct TaskView: Encodable {
        let id: UUID
        let name: String
        let prompt: String
        let providerID: UUID
        let provider: String
        let model: String
        let standing: ModelStanding
        let files: [UUID]
        let source: Source
        let timing: RecurrenceForm
        let budget: TaskBudget
        /// This month's use, and what it cost where there is a price. Without one the cost is unknown, not zero.
        let used: Usage
        let cost: Cost?
        let approval: TaskApproval.Standing
        let approvedUntil: Date?
        /// Send it back to approve exactly what this view shows. Nil when a file is gone.
        let scope: String?
        let state: DigestSchedule.State
        /// The next few runs. Empty when it isn't on.
        let upcoming: [Date]
    }

    /// What a run asks, in names a person knows.
    private struct Source: Encodable {
        let provider: String
        let model: String
        let files: [String]
        /// Files that were removed.
        let missing: Int
    }

    enum RunStatus: String, Encodable {
        case done, failed, stopped
        /// Being sent, or being answered.
        case running
        /// Nothing was sent.
        case skipped
        /// Its person took it back before it was sent.
        case cancelled
        /// Home stopped at the moment of sending.
        case uncertain
        /// Its chat was deleted, so how it ended isn't known any more.
        case deleted
    }

    private struct RunView: Encodable {
        let id: Int
        let name: String
        let due: Date
        /// The time zone of its task. Nil when that was removed.
        let zone: String?
        let started: Date
        /// Nil when nothing was sent, or when its chat was deleted.
        let chat: UUID?
        /// How the answer ended. Nil without a chat.
        let state: ChatMessage.State?
        let status: RunStatus
        /// Nil when both the chat and the task are gone.
        let source: Source?
        /// Why there is no whole answer, in our own words. Never a provider's.
        let problem: String
        let outcome: PromptRun.Outcome
        /// Whether asking for it again is safe, or may repeat what the provider already did. Nil when it isn't offered.
        let retry: PromptRun.Retry?
        let retryOf: Int?
        let retriedBy: Int?
        /// It is being sent or answered.
        let canCancel: Bool
    }

    private struct TasksView: Encodable {
        let available: Bool
        let tasks: [TaskView]
        let runs: [RunView]
    }

    func known(in chats: ChatStore) throws -> [UUID: ChatSummary] {
        Dictionary(try chats.chats().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// How a run ended. `known` are the person's chats.
    func outcome(of run: PromptRun, in chats: ChatStore, known: [UUID: ChatSummary]) throws -> (chat: ChatSummary?, reply: ChatMessage?, status: RunStatus) {
        let chat = run.chat.flatMap { known[$0] }
        let reply = try chat.flatMap { try chats.messages(in: $0.id).first { $0.role == "assistant" } }
        let status: RunStatus = switch (reply?.state, run.outcome) {
        case (.done, _): .done
        case (.failed, _): .failed
        case (.stopped, _): .stopped
        case (.pending, _), (nil, .sending): .running
        case (nil, .sent): .deleted
        // Held is for a child's question. No scheduled one ends that way, and the AI would never have got it.
        case (.held, _), (nil, .blocked), (nil, .missed): .skipped
        case (nil, .cancelled): .cancelled
        case (nil, .unknown): .uncertain
        }
        return (chat, reply, status)
    }

    private func tasksView(_ person: Account, now: Date = Date()) throws -> Response {
        let chats = try store.chats(of: person)
        let known = try known(in: chats)
        let titles = Dictionary(try views(for: person).map { ($0.entry.id, $0.entry.title) }, uniquingKeysWith: { first, _ in first })
        func source(_ provider: String, _ model: String, _ files: [UUID]) -> Source {
            let found = files.compactMap { titles[$0] }
            return Source(provider: provider, model: model, files: found, missing: files.count - found.count)
        }
        let tasks = try store.tasks(of: person.id)
        return try Self.json(TasksView(
            available: runsPromptTasks,
            tasks: try tasks.map { task in
                let approval = try store.approval(of: task.id), scope = try? scope(of: task, for: person)
                let spent = try store.spending(of: task, person: person.id, now: now)
                return TaskView(id: task.id, name: task.name, prompt: task.prompt, providerID: task.choice.provider, provider: task.provider,
                         model: task.choice.model, standing: try standing(task.choice), files: task.files,
                         source: source(task.provider, task.choice.model, task.files), timing: RecurrenceForm(task.timing),
                         budget: task.budget, used: spent.used, cost: spent.rate.map { Cost(spent.used, at: $0) },
                         approval: TaskApproval.standing(approval, scope: scope, now: now), approvedUntil: approval?.expires, scope: scope,
                         state: task.state, upcoming: task.next(now: now).map { [$0] + task.timing.preview(after: $0, count: 4) } ?? [])
            },
            runs: try store.taskRuns(of: person.id).prefix(30).map { run in
                let (chat, reply, status) = try outcome(of: run, in: chats, known: known)
                return RunView(id: run.id, name: run.name, due: run.due, zone: run.zone, started: run.started, chat: chat?.id, state: reply?.state, status: status,
                               source: chat.map { source($0.providerName, $0.model, $0.files) }
                                   ?? tasks.first { $0.id == run.task }.map { source($0.provider, $0.choice.model, $0.files) },
                               problem: run.problem.isEmpty ? reply?.note ?? "" : run.problem,
                               outcome: run.outcome, retry: runsPromptTasks ? run.retry(state: reply?.state) : nil, retryOf: run.retryOf, retriedBy: run.retriedBy,
                               canCancel: run.outcome == .sending || reply?.state == .pending)
            }))
    }

    private func standing(_ choice: ModelChoice) throws -> ModelStanding {
        ModelStanding(try store.models(of: choice.provider).first { $0.id == choice.model })
    }

    /// Nobody is watching when a task runs, so its model must have answered here before. No other model is tried.
    private func proven(_ choice: ModelChoice) throws -> (Provider, ProviderModel) {
        let known = try standing(choice)
        guard known == .working, let found = try usable(choice.provider, choice.model) else {
            switch known {
            case .removed: throw HomeError.missing("The model or its provider was removed, so nothing was sent. Make a new task with another model.")
            case .off: throw HomeError.missing("The model is turned off in this home, so nothing was sent.")
            default: throw HomeError.invalid("The model hasn’t answered in this home, or didn’t work last time, so nothing was sent. Try it in a chat first.")
            }
        }
        return found
    }

    /// Sends what is due. A run becomes a new chat of its person, so it can be read, stopped and continued like any other.
    /// The clock is read anew at every step, because the tasks before this one, or a backup, can hold it up for minutes.
    /// It is read while the database is held, so it must not use it.
    func runDueTasks(clock: @escaping @Sendable () -> Date = { Date() }) async throws {
        guard runsPromptTasks else { return }
        for (task, person, due) in try store.dueTasks(now: clock()) {
            let now = clock()
            // Someone may have turned them off since the last one.
            guard runsPromptTasks else { return }
            // Too late by now, or another run is due. The next look settles that.
            guard task.timing.standing(first: task.first, processed: task.processed, now: now) == .due(due) else { continue }
            // One person's trouble must not hold up the others.
            guard let run = try? store.claim(task, for: person, due: due, now: now) else { continue }
            do {
                try await begin(task, run: run, for: person, clock: clock)
            } catch {
                // It failed before anything was sent.
                let problem = (error as? LocalizedError)?.errorDescription ?? HomeError.storage.localizedDescription
                switch error as? HomeError {
                // Turned off meanwhile. The task stays as it was, for when they are turned on again.
                case ReplyCenter.full, .questionsOff: try? store.release(run, of: task, due: due)
                // The next month settles this one by itself.
                case .monthlyLimit, .taskLimit: try? store.taskBlocked(run, of: task, problem, stops: false)
                // The task stays on, so that a yes is all it takes.
                case .unapproved: try? store.taskBlocked(run, of: task, problem, stops: false)
                case .cancelled: try? store.taskBlocked(run, of: task, problem, outcome: .cancelled, stops: false)
                default: try? store.taskBlocked(run, of: task, problem, stops: true)
                }
            }
        }
    }

    private func begin(_ task: PromptTask, run: Int, again: Bool = false, for person: UUID, clock: @escaping @Sendable () -> Date) async throws {
        let chat = try await send(task, run: run, again: again, for: person, clock: clock)
        if (try? store.taskSent(run, chat: chat)) == true { await replies.stop(chat) }
    }

    /// Only a person asks for a run again. Home itself never does.
    func runAgain(_ old: PromptRun, for person: UUID, clock: @escaping @Sendable () -> Date = { Date() }) async throws {
        guard let (task, run) = try store.claimRetry(of: old, for: person, now: Date()) else { return }
        do { try await begin(task, run: run, again: true, for: person, clock: clock) } catch {
            if [ReplyCenter.full, .questionsOff].contains(error as? HomeError) {
                try? store.releaseRetry(run)
                throw error
            }
            // It says why in the list, and can be asked for again from there.
            try store.taskBlocked(run, of: task, (error as? LocalizedError)?.errorDescription ?? HomeError.storage.localizedDescription,
                                  outcome: error as? HomeError == .cancelled ? .cancelled : .blocked, stops: false)
        }
    }

    private func send(_ task: PromptTask, run: Int, again: Bool, for person: UUID, clock: @escaping @Sendable () -> Date) async throws -> UUID {
        let store = self.store
        let account = try store.db.locked { try store.active(person) }
        let (provider, model) = try proven(task.choice)
        let zone = TimeZone(identifier: task.timing.zoneID) ?? .current
        let instructions = ChatInstructions.forSend(text: try store.homeInstructions(for: account.role), at: clock(), in: zone, setting: ProviderClient(provider: provider).setting(of: model))
        let bill = ReplyBill(reserve: { bytes, output in
            // Right before sending, on the actor that also stops a person's replies.
            try store.checkStillWanted(task, for: person, again: again)
            try store.checkNotCancelled(run)
            _ = try self.proven(task.choice)
            try self.checkApproval(of: task.id, for: person, now: clock())
            guard self.runsPromptTasks else { throw HomeError.questionsOff }
            return try store.reserve(for: person, provider: provider, model: model.id, bytes: bytes, output: output, task: task, now: clock())
        }, settle: { try? store.settle($0, $1) }, refusal: {
            // Saving the chat can wait for a backup. The approval can end meanwhile, or the feature be turned off.
            do {
                try store.checkNotCancelled(run)
                try self.checkApproval(of: task.id, for: person, now: clock())
                // Last, so that nothing leaves once someone has turned them off.
                guard self.runsPromptTasks else { throw HomeError.questionsOff }
            } catch { return (error as? HomeError ?? .storage).localizedDescription }
            return nil
        })
        return try await replies.start(person: person, store: try store.chats(of: account), chat: nil, prompt: task.prompt,
                                       about: task.files.isEmpty ? nil : try question(about: task.files, for: account),
                                       client: ProviderClient(provider: provider), model: model, instructions: instructions, bill: bill,
                                       onSign: { try? store.record($0, for: model.id, of: provider) }).id
    }

    private static func run(_ context: BasicRequestContext) throws -> Int {
        guard let id = context.parameters.get("id").flatMap({ Int($0) }) else { throw HomeError.missing("This run is no longer listed.") }
        return id
    }

    func addPromptTasks(to router: Router<BasicRequestContext>) {
        router.get("/api/tasks") { request, _ in try self.tasksView(try self.reader(request)) }

        struct Form: Decodable {
            let name: String
            let prompt: String
            let provider: UUID
            let model: String
            let files: [UUID]?
            let when: RecurrenceForm
            /// The most it may use in a month. There is no task without one.
            let limit: Limit
        }
        struct Limit: Decodable {
            let tokens: Int
            var currency: String?
            var amount: String?
        }
        router.post("/api/tasks") { request, _ in
            _ = try self.reader(request)
            let form = try await Self.body(Form.self, request)
            let person = try self.reader(request), now = Date()
            guard self.runsPromptTasks else { throw HomeError.questionsOff }
            let name = try ProviderRules.name(form.name), prompt = form.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { throw HomeError.invalid("Write what to ask first.") }
            guard prompt.utf8.count <= HomeStore.promptLimit else { throw HomeError.invalid("This is too long for a task.") }
            let (provider, model) = try self.proven(ModelChoice(provider: form.provider, model: form.model))
            let budget = try TaskBudget.checked(tokens: form.limit.tokens, currency: form.limit.currency, amount: form.limit.amount)
            // Says now, rather than at the first run, that an amount can't be kept without a price.
            if budget.money != nil { _ = try budget.room(for: 0, output: 0, after: Usage(), at: try self.store.db.locked { try self.store.savedRate(of: .init(provider: provider.id, model: model.id)) }) }
            let files = form.files ?? []
            guard Set(files).count == files.count, try self.files(files, for: person).count == files.count else {
                throw HomeError.missing("One of these files can’t be used. Reload the page and choose again.")
            }
            try self.store.addTask(name, prompt: prompt, provider: provider, model: model.id, files: files,
                                   timing: try form.when.timing(now: now), budget: budget, for: person.id, now: now)
            return try self.tasksView(person)
        }

        // Shows when a task would run before anyone saves it. It changes nothing, so it works while tasks are off.
        router.post("/api/tasks/preview") { request, _ in
            _ = try self.reader(request)
            let form = try await Self.body(RecurrenceForm.self, request)
            _ = try self.reader(request)
            let now = Date()
            return try Self.json(["dates": try form.timing(now: now).preview(after: now)])
        }

        struct Change: Decodable { let active: Bool }
        router.patch("/api/tasks/:id") { request, context in
            let form = try await Self.body(Change.self, request)
            let person = try self.reader(request)
            guard self.runsPromptTasks || !form.active else { throw HomeError.questionsOff }
            try self.store.setTask(try Self.id(context), active: form.active, of: person.id)
            return try self.tasksView(person)
        }
        struct Yes: Decodable {
            /// As the page got it with the task, so nobody approves something they didn't see.
            let scope: String
            let days: Int
        }
        router.post("/api/tasks/:id/approval") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Yes.self, request)
            let person = try self.reader(request), id = try Self.id(context), now = Date()
            let task = try self.store.db.locked { try self.store.ownTask(id, of: person.id) }
            guard self.runsPromptTasks else { throw HomeError.questionsOff }
            guard TaskApproval.days.contains(form.days) else { throw HomeError.invalid("Approve a task for 1 to 90 days.") }
            guard try self.scope(of: task, for: person) == form.scope else {
                throw HomeError.busy("This task or one of its files changed. Reload the page and review it again.")
            }
            try self.store.setApproval(TaskApproval(scope: form.scope, given: now, expires: now.addingTimeInterval(Double(form.days) * 86_400)), of: id, for: person.id)
            return try self.tasksView(person)
        }
        // Works while tasks are off, because taking a yes back is always safe.
        router.delete("/api/tasks/:id/approval") { request, context in
            let person = try self.reader(request)
            try self.store.setApproval(nil, of: try Self.id(context), for: person.id)
            return try self.tasksView(person)
        }

        // Both can be sent twice without doing anything twice.
        router.post("/api/task-runs/:id/cancel") { request, context in
            let person = try self.reader(request)
            if let chat = try self.store.cancelTaskRun(try Self.run(context), of: person.id) { await self.replies.stop(chat) }
            return try self.tasksView(person)
        }
        struct Again: Decodable {
            /// The person was told that the provider may have it already.
            let acceptRepeat: Bool
        }
        router.post("/api/task-runs/:id/retry") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Again.self, request)
            let person = try self.reader(request)
            let run = try self.store.taskRun(try Self.run(context), of: person.id)
            guard self.runsPromptTasks else { throw HomeError.questionsOff }
            guard run.retriedBy == nil else { return try self.tasksView(person) }
            let chats = try self.store.chats(of: person)
            let state = try run.chat.flatMap { try? chats.messages(in: $0).first { $0.role == "assistant" }?.state }
            guard let retry = run.retry(state: state) else { throw HomeError.busy("This run can’t be tried again.") }
            guard retry == .safe || form.acceptRepeat else {
                throw HomeError.busy("The provider may have received this question already, and may charge for it again. Confirm that you want to send it once more.")
            }
            try await self.runAgain(run, for: person.id)
            return try self.tasksView(person)
        }

        router.delete("/api/tasks/:id") { request, context in
            let person = try self.reader(request)
            try self.store.deleteTask(try Self.id(context), of: person.id)
            return try self.tasksView(person)
        }
    }
}
