import XCTest
import ChatCore
@testable import Desktop

private final class MemoryStore: ChatStorage {
    var data: Data?
    var fail = false
    var nvidia: String?
    var denyNvidia = false
    func nvidiaKey() throws -> String? {
        if denyNvidia { throw CocoaError(.fileReadNoPermission) }
        return nvidia
    }
    func setNvidiaKey(_ key: String?) throws { nvidia = key }
    var key: String?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
        self.data = data
    }
    func apiKey() throws -> String? { key }
    func setAPIKey(_ key: String?) throws { self.key = key }
}

final class ChatModelTests: XCTestCase {
    @MainActor private func makeChat(_ store: MemoryStore) -> ChatModel {
        ChatModel(launch: { request in
            XCTAssertEqual(request.mode, .demo)
            try request.ticket.publish(.answer("Synthetic reply"))
        }, isolated: true, makeStore: { store })
    }

    @MainActor func testLiveSendsRefreshClockAndKeepAdminInstructionsOutOfChatHistory() async throws {
        let store = MemoryStore()
        store.nvidia = "nvapi-fixture"
        store.key = "openai-fixture"
        let setup = makeChat(store)
        XCTAssertEqual(setup.adminInstructions, ChatInstructions.defaultText)
        try setup.saveAdminInstructions("  Use short paragraphs.  ")
        XCTAssertEqual(setup.adminInstructions, "Use short paragraphs.")
        XCTAssertThrowsError(try setup.saveAdminInstructions(String(repeating: "é", count: 2049)))
        store.fail = true
        XCTAssertThrowsError(try setup.saveAdminInstructions("Keep this unsaved."))
        XCTAssertEqual(setup.adminInstructions, "Use short paragraphs.")
        store.fail = false

        var captured: [WorkerRequest] = []
        let chat = ChatModel(launch: { request in
            let encoded = try JSONEncoder().encode(request)
            captured.append(try JSONDecoder().decode(WorkerRequest.self, from: encoded))
            try request.ticket.publish(.answer("Synthetic reply"))
        }, isolated: true, makeStore: { store })
        XCTAssertEqual(chat.adminInstructions, "Use short paragraphs.")
        let time = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T04:58:30Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        chat.mode = .nvidia
        chat.draft = "Local date?"
        chat.send(now: time, timeZone: zone)
        chat.reconcile()
        chat.draft = "Date now?"
        chat.send(now: time.addingTimeInterval(120), timeZone: zone)
        chat.reconcile()

        chat.select(nil)
        chat.mode = .openAI
        chat.draft = "Local time?"
        chat.send(now: time, timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata")))
        chat.reconcile()

        chat.select(nil)
        chat.mode = .demo
        chat.draft = "Demo"
        chat.send(now: time, timeZone: zone)
        chat.reconcile()

        XCTAssertEqual(captured.map(\.mode), [.nvidia, .nvidia, .openAI, .demo])
        guard captured.count == 4 else { return }
        XCTAssertTrue(captured[0].instructions?.contains("2026-12-31T23:58:30-05:00 (America/New_York)") == true)
        XCTAssertTrue(captured[1].instructions?.contains("2027-01-01T00:00:30-05:00 (America/New_York)") == true)
        XCTAssertFalse(captured[1].instructions?.contains("2026-12-31") == true)
        XCTAssertTrue(captured[2].instructions?.contains("2027-01-01T10:28:30+05:30 (Asia/Kolkata)") == true)
        XCTAssertNil(captured[3].instructions)
        XCTAssertTrue(captured.prefix(3).allSatisfy { $0.instructions?.contains("Use short paragraphs.") == true })
        XCTAssertEqual(captured[1].messages.map(\.role), ["user", "assistant", "user"])
        XCTAssertFalse(chat.chats.flatMap(\.messages).contains { $0.text.contains("Use short paragraphs.") })
        XCTAssertFalse(String(decoding: try XCTUnwrap(store.data), as: UTF8.self).contains("2026-12-31"))
        try chat.saveAdminInstructions(ChatInstructions.defaultText)
        XCTAssertEqual(makeChat(store).adminInstructions, ChatInstructions.defaultText)
    }

    @MainActor func testDeletingScheduledNoteRevokesWorkerAndHistoryReopens() throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        let note = try KnowledgeSource(kind: .note, title: "Permits", bytes: Data("Renew permit".utf8))
        let other = try KnowledgeSource(kind: .note, title: "Other", bytes: Data("Decoy".utf8))
        try chat.saveSource(note)
        try chat.saveSource(other)
        try chat.createDigest(name: "Permit digest", scope: [note.id])
        let actionID = try XCTUnwrap(chat.digestActions.first?.id)
        let week = ScheduleTiming.weekly(weekday: 2, hour: 8, minute: 0, zoneID: "UTC")
        var launches = 0
        try chat.scheduleDigest(actionID: actionID, timing: week) { request in
            launches += 1
            XCTAssertEqual(request.notes, [note])
        }
        let ticket = try XCTUnwrap(chat.digest)
        defer { ticket.cleanUp() }
        let reopened = makeChat(store)
        XCTAssertEqual(reopened.digest?.id, ticket.id)
        XCTAssertEqual(launches, 1)
        try reopened.deleteSource(other.id)
        XCTAssertFalse(ticket.isStopped)
        try reopened.deleteSource(note.id)
        XCTAssertTrue(ticket.isStopped)
        XCTAssertTrue(makeChat(store).sources.isEmpty)
    }

    @MainActor func testReplacementLaunchFailurePreservesEarlierDigest() throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        let note = try KnowledgeSource(kind: .note, title: "Permits", bytes: Data("Renew permit".utf8))
        try chat.saveSource(note)
        try chat.createDigest(name: "Permit digest", scope: [note.id])
        let actionID = try XCTUnwrap(chat.digestActions.first?.id)
        let week = ScheduleTiming.weekly(weekday: 2, hour: 8, minute: 0, zoneID: "UTC")
        try chat.scheduleDigest(actionID: actionID, timing: week) { _ in }
        let previous = try XCTUnwrap(chat.digest)
        defer { previous.cleanUp() }
        let report = DigestReport(due: previous.first, citations: [])
        try previous.publish(report)
        try chat.stopDigest()
        XCTAssertThrowsError(try chat.scheduleDigest(actionID: actionID, timing: week) { _ in
            throw CocoaError(.fileReadNoPermission)
        })
        let reopened = makeChat(store)
        let replacement = try XCTUnwrap(reopened.digest)
        defer { replacement.cleanUp() }
        XCTAssertTrue(replacement.isStopped)
        XCTAssertEqual(reopened.previousDigests.map(\.id), [previous.id])
        XCTAssertEqual(try reopened.previousDigests.first?.reports(), [report])
    }

    @MainActor func testLegacyWeeklyDigestKeepsItsScheduleAndReceipt() throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        let note = try KnowledgeSource(kind: .note, title: "Permits", bytes: Data("Renew permit".utf8))
        try chat.saveSource(note)
        try chat.createDigest(name: "Permits", scope: [note.id])
        let action = try XCTUnwrap(chat.digestActions.first)
        let timing = ScheduleTiming.weekly(weekday: 2, hour: 8, minute: 0, zoneID: "UTC")
        try chat.scheduleDigest(actionID: action.id, timing: timing) { _ in }
        let prior = try XCTUnwrap(chat.digest)
        defer { prior.cleanUp() }
        let result = DigestReport(due: prior.first, citations: [])
        try prior.publish(result)

        var history = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(store.data)) as? [String: Any])
        var legacy = try XCTUnwrap(history["digest"] as? [String: Any])
        legacy["action"] = nil
        legacy["timing"] = nil
        legacy["week"] = ["weekday": 2, "hour": 8, "minute": 0, "zoneID": "UTC"]
        legacy["sourceIDs"] = [note.id.uuidString]
        history["digest"] = legacy
        history["scheduleModel"] = history.removeValue(forKey: "actionModel")
        history["actions"] = nil
        store.data = try JSONSerialization.data(withJSONObject: history)

        let reopened = makeChat(store)
        let migrated = try XCTUnwrap(reopened.digest)
        XCTAssertEqual(migrated.id, prior.id)
        XCTAssertEqual(migrated.timing, timing)
        XCTAssertEqual(reopened.digestActions, [migrated.action])
        XCTAssertEqual(try migrated.reports(), [result])
        try reopened.deleteSource(note.id)
        XCTAssertTrue(prior.isStopped)
    }

    @MainActor func testKnowledgeCorrectionDeletionAndProviderIsolation() async throws {
        let store = MemoryStore()
        store.nvidia = "synthetic credential"
        store.data = Data(#"{"chats":[],"model":"gpt-4.1-mini"}"#.utf8)

        let chat = ChatModel(launch: { request in
            XCTAssertEqual(request.mode, .nvidia)
            XCTAssertEqual(request.messages.map(\.text), ["Hello provider"])
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                .contains("PRIVATE-MARKER"))
            try request.ticket.publish(.answer("Hello"))
        }, isolated: true, makeStore: { store })
        XCTAssertNil(chat.storageFailure)
        XCTAssertTrue(chat.sources.isEmpty)

        let fact = try KnowledgeSource(kind: .fact, title: "Renewal", bytes: Data("PRIVATE-MARKER 2027-03-04".utf8))
        try chat.saveSource(fact)
        struct LegacyHistory: Decodable { let model: String }
        XCTAssertThrowsError(try JSONDecoder().decode(LegacyHistory.self, from: XCTUnwrap(store.data)))
        let prior = try XCTUnwrap(KnowledgeSearch.find("2027-03-04", in: chat.sources, scope: [fact.id]).first)
        chat.draft = "Hello provider"
        chat.send()
        for _ in 0..<100 where chat.busy { await Task.yield() }
        XCTAssertFalse(chat.busy)

        let reopened = makeChat(store)
        XCTAssertEqual(reopened.sources, [fact])
        let correction = try KnowledgeSource(kind: .fact, title: "Renewal", bytes: Data("PRIVATE-MARKER 2027-04-04".utf8))
        try reopened.saveSource(correction, replacing: fact.id)
        XCTAssertNil(prior.resolve(in: reopened.sources, scope: [fact.id, correction.id]))
        XCTAssertTrue(KnowledgeSearch.find("2027-03-04", in: reopened.sources, scope: [correction.id]).isEmpty)

        store.fail = true
        XCTAssertThrowsError(try reopened.deleteSource(correction.id))
        XCTAssertEqual(reopened.sources, [correction])
        store.fail = false
        try reopened.deleteSource(correction.id)
        XCTAssertTrue(makeChat(store).sources.isEmpty)
    }

    @MainActor func testRestartAfterSendBeforeReplyAndManualReuse() async throws {
        let store = MemoryStore()
        let first = ChatModel(launch: { _ in }, isolated: true, makeStore: { store })
        first.draft = "Remember Maple"
        first.send()
        // No suspension yet. Only the synchronous pre-dispatch commit can be visible.
        XCTAssertTrue(first.busy)
        first.stop()
        let snapshot = try XCTUnwrap(store.data)
        store.nvidia = "fixture"
        let reopened = makeChat(store)
        let chat = try XCTUnwrap(reopened.selected)
        XCTAssertEqual(chat.mode, .demo)
        XCTAssertEqual(chat.title, "Remember Maple")
        XCTAssertTrue(chat.needsReview)
        XCTAssertTrue(chat.completedMessages.isEmpty)
        XCTAssertFalse(reopened.busy)
        XCTAssertTrue(reopened.draft.isEmpty)
        await Task.yield()
        XCTAssertEqual(store.data, snapshot)
        reopened.draft = chat.messages[0].text
        reopened.send()
        for _ in 0..<100 where reopened.busy { await Task.yield() }
        XCTAssertEqual(reopened.selected?.id, chat.id)
        XCTAssertEqual(reopened.selected?.completedMessages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(reopened.selected?.messages.map(\.role), ["interrupted", "user", "assistant"])
    }

    @MainActor func testFailedCheckpointDoesNotDispatchOrClearDraft() async {
        let store = MemoryStore()
        store.fail = true
        let chat = makeChat(store)
        chat.draft = "Keep this draft"
        chat.send()
        XCTAssertFalse(chat.busy)
        XCTAssertEqual(chat.draft, "Keep this draft")
        XCTAssertTrue(chat.chats.isEmpty)
        XCTAssertNil(store.data)
        XCTAssertNotNil(chat.error)
    }

    @MainActor func testExistingHistoryAndFailedReplySave() async throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        chat.draft = "Original"
        chat.send()
        for _ in 0..<100 where chat.busy { await Task.yield() }
        let prior = try XCTUnwrap(chat.selected)
        chat.draft = "Unfinished follow-up"
        chat.send()
        store.fail = true
        for _ in 0..<100 where chat.busy { await Task.yield() }
        XCTAssertTrue(chat.unsaved)
        store.fail = false
        let recovered = try XCTUnwrap(makeChat(store).selected)
        XCTAssertEqual(recovered.id, prior.id)
        XCTAssertEqual(Array(recovered.completedMessages.prefix(2)), prior.messages)
        XCTAssertEqual(recovered.messages[2].text, "Unfinished follow-up")
        XCTAssertFalse(recovered.needsReview)
        XCTAssertEqual(recovered.messages.count, 4)
        XCTAssertEqual(makeChat(store).selected, recovered)
    }

    @MainActor func testReconnectBeforeCompletionNeverRelaunches() async throws {
        let store = MemoryStore()
        var starts = 0
        var original: ChatModel? = ChatModel(launch: { _ in starts += 1 }, isolated: true, makeStore: { store })
        original?.draft = "Synthetic slow task"
        original?.send()
        let job = try XCTUnwrap(original?.job)
        defer { job.cleanUp() }
        original = nil
        let reopened = ChatModel(launch: { _ in starts += 1 }, isolated: true, makeStore: { store })
        XCTAssertTrue(reopened.busy)
        XCTAssertEqual(reopened.pending, "Synthetic slow task")
        reopened.send()
        try job.publish(.answer("Done"))
        reopened.reconcile()
        reopened.reconcile()
        XCTAssertFalse(reopened.busy)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(reopened.selected?.messages.map(\.text), ["Synthetic slow task", "Done"])
        XCTAssertEqual(makeChat(store).selected, reopened.selected)
    }

    @MainActor func testLaunchFailureDoesNotResend() async throws {
        let store = MemoryStore()
        let chat = ChatModel(launch: { _ in throw WorkerLaunch.Failure.signature },
                             isolated: true, makeStore: { store })
        chat.draft = "Preserve me"
        chat.send()
        XCTAssertFalse(chat.busy)
        XCTAssertNotNil(chat.error)
        let reopened = makeChat(store)
        XCTAssertNil(reopened.job)
        XCTAssertEqual(reopened.selected?.messages.last?.text, "Preserve me")
        XCTAssertEqual(reopened.selected?.needsReview, true)
    }

    @MainActor func testDeniedProviderAndWrongField() async throws {
        let store = MemoryStore()
        store.denyNvidia = true
        store.key = "fixture"
        let chat = makeChat(store)
        XCTAssertNil(chat.storageFailure)
        XCTAssertTrue(chat.hasKey)
        XCTAssertEqual(chat.mode, .demo)
        XCTAssertThrowsError(try chat.configure(key: nil, model: "nvapi-fixture", remove: false))
        XCTAssertNil(store.data)
    }

    @MainActor func testNvidiaCannotRerouteAnExistingChat() async throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        chat.draft = "Demo only"
        chat.send()
        for _ in 0..<100 where chat.busy { await Task.yield() }
        let id = try XCTUnwrap(chat.selection)
        try chat.configure(key: "fixture", model: chat.model, remove: false, provider: .nvidia)
        XCTAssertNil(store.key)
        XCTAssertEqual(chat.activeMode, .nvidia)
        XCTAssertEqual(chat.activeModel, Nemotron.model)
        XCTAssertNil(chat.selected)
        chat.select(id)
        XCTAssertEqual(chat.activeMode, .demo)
        let reopened = makeChat(store)
        XCTAssertEqual(reopened.activeMode, .nvidia)
        XCTAssertNil(reopened.selected)
        try reopened.configure(key: nil, model: chat.model, remove: true, provider: .nvidia)
        XCTAssertNil(store.nvidia)
    }

    @MainActor func testDemoSaveFailureThenReopenAndDelete() async throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        chat.draft = "Test conversation"
        chat.send()
        store.fail = true // The initial write succeeded. Fail the reply commit.
        for _ in 0..<100 where chat.busy { await Task.yield() }
        XCTAssertTrue(chat.unsaved)
        chat.select(nil)
        XCTAssertTrue(chat.unsaved)
        store.fail = false
        chat.retrySave()
        XCTAssertFalse(chat.unsaved)
        let reopened = makeChat(store)
        XCTAssertEqual(reopened.selected?.messages.count, 2)
        XCTAssertEqual(reopened.selected?.mode, .demo)
        reopened.delete(try XCTUnwrap(reopened.selection))
        XCTAssertTrue(makeChat(store).chats.isEmpty)
    }

    @MainActor func testKeySetupDoesNotSendOrConvertDraft() async throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        chat.draft = "Offline only"
        try chat.configure(key: "synthetic", model: "sample", remove: false)
        XCTAssertEqual(chat.activeMode, .demo)
        XCTAssertEqual(chat.draft, "Offline only")
        try chat.configure(key: nil, model: "sample", remove: true)
        chat.mode = .openAI
        chat.draft = "Unsent"
        chat.send()
        XCTAssertTrue(chat.settings)
        try chat.configure(key: "synthetic", model: "sample", remove: false)
        XCTAssertEqual(chat.draft, "Unsent")
        XCTAssertFalse(chat.busy)
        XCTAssertTrue(chat.chats.isEmpty)
    }
}

extension ChatModelTests {
    @MainActor func testAssistantSharesOnlySelectedCitationsAndKeepsChatDraft() async throws {
        let store = MemoryStore()
        store.key = "openai-fixture"
        store.nvidia = "nvapi-fixture"
        var sent = [WorkerRequest]()
        let chat = ChatModel(launch: { request in
            sent.append(request)
            try request.ticket.publish(.answer("Synthetic reply"))
        }, isolated: true, makeStore: { store })
        let note = try KnowledgeSource(kind: .note, title: "Permit.md", bytes: Data("Private introduction\n- [ ] Renew permit".utf8))
        let other = try KnowledgeSource(kind: .note, title: "Other.md", bytes: Data("Secret decoy".utf8))
        try chat.saveSource(note)
        try chat.saveSource(other)
        try chat.createDigest(name: "Permit", scope: [note.id])
        try chat.scheduleDigest(actionID: XCTUnwrap(chat.digestActions.first?.id),
                                timing: .once(at: Date().addingTimeInterval(60), zoneID: "UTC")) { _ in }
        let ticket = try XCTUnwrap(chat.digest)
        defer { ticket.cleanUp() }
        try ticket.publish(DigestReport(due: ticket.first, citations: DigestContent.citations(from: [note], scope: ticket.sourceIDs)))
        let result = try XCTUnwrap(ActivitySnapshot.read(chat).reports.first)
        chat.draft = "Unsent draft"
        XCTAssertEqual(chat.assistantMode, .nvidia)
        chat.assistantMode = .openAI
        chat.assistantDraft = "Pending question"
        chat.mode = .demo
        chat.mode = .nvidia
        XCTAssertEqual(chat.assistantMode, .openAI)
        let answer = try XCTUnwrap(chat.askAssistant("What is due?", including: .digest(result.id)))
        XCTAssertNil(chat.askAssistant("Duplicate", including: nil))
        chat.reconcile()
        XCTAssertEqual(chat.mode, .nvidia)
        XCTAssertEqual(chat.draft, "Unsent draft")
        XCTAssertNil(chat.selection)
        let first = try XCTUnwrap(sent.first)
        XCTAssertEqual(first.mode, .openAI)
        XCTAssertEqual(first.model, chat.model)
        XCTAssertEqual(first.messages.count, 1)
        let payload = try XCTUnwrap(first.messages.first)
        XCTAssertEqual(payload.role, "user")
        XCTAssertTrue(payload.text.contains("Renew permit"))
        XCTAssertFalse(payload.text.contains("Private introduction"))
        XCTAssertFalse(payload.text.contains("decoy"))
        XCTAssertFalse(payload.text.contains("draft"))
        XCTAssertEqual(makeChat(store).chats.first { $0.id == answer }?.messages.map(\.text), ["What is due?", "Synthetic reply"])
        let restored = makeChat(store)
        restored.select(answer)
        XCTAssertEqual(restored.selected?.usedReference, true)
        restored.draft = "Never replay derived replies"
        restored.send()
        XCTAssertNil(restored.job)
        XCTAssertNil(restored.error)
        chat.assistantMode = .nvidia
        XCTAssertNotNil(chat.askAssistant("Read this", including: .note(note.id)))
        chat.reconcile()
        XCTAssertEqual(sent.last?.mode, .nvidia)
        XCTAssertEqual(sent.last?.model, Nemotron.model)
        XCTAssertTrue(sent.last?.messages.first?.text.contains("Private introduction") == true)
        XCTAssertNotNil(chat.askAssistant("Alone", including: nil))
        chat.reconcile()
        XCTAssertEqual(sent.last?.messages.map(\.text), ["Alone"])
        try chat.deleteSource(note.id)
        XCTAssertNil(chat.askAssistant("Deleted", including: .digest(result.id)))
        XCTAssertNil(chat.askAssistant("Deleted", including: .note(note.id)))
        store.fail = true
        XCTAssertNil(chat.askAssistant("No save", including: nil))
        store.fail = false
        store.nvidia = nil
        XCTAssertNil(chat.askAssistant("No key", including: nil))
        XCTAssertTrue(chat.settings)
        XCTAssertEqual(sent.count, 3)
    }
}

extension ChatModelTests {
    @MainActor func testWorkspaceFollowUpsRestoreHistoryAndRevalidateNoteAndRun() async throws {
        let store = MemoryStore()
        store.key = "fixture"
        store.nvidia = "fixture"
        var sent = [WorkerRequest]()
        func load() -> ChatModel {
            ChatModel(launch: {
                sent.append($0)
                try $0.ticket.publish(.answer("Answer \(sent.count)"))
            }, isolated: true, makeStore: { store })
        }
        let chat = load()
        let note = try KnowledgeSource(kind: .note, title: "Trip", bytes: Data("Private intro\n- [ ] Buy ticket".utf8))
        try chat.saveSource(note)
        try chat.createDigest(name: "Trip tasks", scope: [note.id])
        try chat.scheduleDigest(actionID: XCTUnwrap(chat.digestActions.first?.id),
                                timing: .once(at: Date().addingTimeInterval(60), zoneID: "UTC")) { _ in }
        let ticket = try XCTUnwrap(chat.digest)
        defer { ticket.cleanUp() }
        try ticket.publish(DigestReport(due: ticket.first, citations: DigestContent.citations(from: [note], scope: ticket.sourceIDs)))
        let run = AssistantContext.digest(try XCTUnwrap(ActivitySnapshot.read(chat).reports.first?.id))
        let source = AssistantContext.note(note.id)
        chat.assistantMode = .openAI
        let first = try XCTUnwrap(chat.askAssistant("Checklist?", including: run))
        chat.reconcile()
        chat.assistantMode = .nvidia
        let second = try XCTUnwrap(chat.askAssistant("Details?", including: source))
        chat.reconcile()
        let reopened = load()
        XCTAssertNil(reopened.askAssistant("Wrong scope", including: source, continuing: first))
        XCTAssertNil(reopened.askAssistant("Wrong attachment", including: source, continuing: first, workspace: run))
        XCTAssertEqual(reopened.askAssistant("And next?", including: nil, continuing: first, workspace: run), first)
        reopened.reconcile()
        let request = try XCTUnwrap(sent.last)
        XCTAssertEqual(request.mode, .openAI)
        XCTAssertEqual(request.messages.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(request.messages.prefix(2).map(\.text), ["Checklist?", "Answer 1"])
        XCTAssertTrue(request.messages.last!.text.contains("Buy ticket"))
        XCTAssertFalse(request.messages.last!.text.contains("Private intro"))
        XCTAssertEqual(reopened.askAssistant("What else?", including: nil, continuing: second, workspace: source), second)
        reopened.reconcile()
        XCTAssertEqual(sent.last?.mode, .nvidia)
        XCTAssertTrue(sent.last!.messages.last!.text.contains("Private intro"))
        XCTAssertEqual(reopened.chats.count, 2)
        XCTAssertEqual(load().chats.first?.messages.count, 4)
        try reopened.deleteSource(note.id)
        XCTAssertNil(reopened.askAssistant("Again", including: nil, continuing: second, workspace: source))
        XCTAssertNil(reopened.askAssistant("Again", including: nil, continuing: first, workspace: run))
        XCTAssertEqual(sent.count, 4)
    }

    @MainActor func testUnsharedFollowUpsAndLegacyReferences() async throws {
        let store = MemoryStore()
        let chat = makeChat(store)
        let id = try XCTUnwrap(chat.askAssistant("First", including: nil))
        chat.reconcile()
        XCTAssertEqual(chat.askAssistant("Next", including: nil, continuing: id), id)
        chat.reconcile()
        XCTAssertEqual(chat.chats.count, 1)
        XCTAssertEqual(chat.chats.first?.messages.count, 4)
        let legacy = Conversation(mode: .openAI, model: "fixture", usedReference: true)
        chat.chats.append(legacy)
        XCTAssertNil(chat.askAssistant("Replay", including: nil, continuing: legacy.id))
        chat.delete(id)
        XCTAssertNil(chat.askAssistant("Missing", including: nil, continuing: id))
    }
}
