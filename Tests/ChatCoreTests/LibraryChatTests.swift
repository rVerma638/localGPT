import XCTest
@testable import ChatCore
@testable import Desktop

final class LibraryChatTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func write(_ name: String, _ text: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    @MainActor private func makeChat(_ store: MemoryStore, reply: String = "Reply",
                                     sent: @escaping (WorkerRequest) -> Void = { _ in }) -> ChatModel {
        ChatModel(launch: { request in
            sent(request)
            try request.ticket.publish(.answer(reply))
        }, isolated: true, makeStore: { store })
    }

    @MainActor func testEarlierSourcesMoveOnceAndStayDeleted() throws {
        let store = MemoryStore()
        let note = try KnowledgeSource(kind: .note, title: "Permit.md", bytes: Data("Renew permit A-17".utf8))
        let fact = try KnowledgeSource(kind: .fact, title: "Rent", bytes: Data("Rent is 900".utf8))
        // The format written by builds that kept sources inside the history file.
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode([note, fact]))
        store.data = try JSONSerialization.data(withJSONObject: ["chats": [], "defaultModel": "earlier-model", "sources": encoded])
        let original = store.data

        store.fail = true
        XCTAssertNotNil(makeChat(store).storageFailure)
        XCTAssertEqual(store.data, original)
        store.fail = false

        let chat = makeChat(store)
        XCTAssertNil(chat.storageFailure)
        XCTAssertEqual(chat.sources, [note, fact])
        XCTAssertEqual(chat.model, "earlier-model")
        XCTAssertEqual(try chat.searchLibrary("A-17", scope: [note.id]).count, 1)
        let history = String(decoding: try XCTUnwrap(store.data), as: UTF8.self)
        XCTAssertFalse(history.contains("Renew permit"))
        XCTAssertTrue(history.contains("libraryModel"))

        try chat.deleteSource(note.id)
        XCTAssertEqual(makeChat(store).sources, [fact])
    }

    @MainActor func testAsksOnlyChosenFilesAndKeepsCheckedCitations() async throws {
        let store = MemoryStore()
        store.nvidia = "nvapi-fixture"
        var sent: [WorkerRequest] = []
        let chat = makeChat(store, reply: "It is 1200 euros [S1]. See [S9].") { sent.append($0) }
        chat.assistantMode = .nvidia
        let filler = String(repeating: "Nothing relevant on this line.\n", count: 3000)
        let failures = await chat.importFiles([
            try write("Lease.txt", filler + "\nThe deposit is 1200 euros.\n"),
            try write("Broken.bin", "\0"),
            try write("Decoy.md", "The deposit is SECRET."),
            try write("Copy.md", "The deposit is SECRET.")
        ])
        XCTAssertEqual(failures.map(\.file), ["Broken.bin", "Copy.md"])
        XCTAssertNil(chat.importStatus)
        XCTAssertEqual(chat.documents.map(\.title), ["Lease.txt"])
        XCTAssertEqual(chat.sources.map(\.title), ["Decoy.md"])

        let lease = try XCTUnwrap(chat.documents.first?.id)
        let decoy = try XCTUnwrap(chat.sources.first?.id)
        let scope = AssistantContext.library([lease])
        let id = try XCTUnwrap(chat.askAssistant("What is the deposit?", including: scope))
        chat.reconcile()
        let payload = try XCTUnwrap(sent.first?.messages.last?.text)
        XCTAssertTrue(payload.contains("1200 euros"))
        XCTAssertFalse(payload.contains("SECRET"))
        XCTAssertLessThanOrEqual(payload.utf8.count, 32_000)

        let reopened = makeChat(store) { sent.append($0) }
        let saved = try XCTUnwrap(reopened.chats.first { $0.id == id })
        XCTAssertEqual(saved.messages.map(\.text), ["What is the deposit?", "It is 1200 euros [S1]. See [S9]."])
        let reference = try XCTUnwrap(saved.messages.last?.references?.first)
        XCTAssertEqual(saved.messages.last?.references?.count, 1)
        XCTAssertEqual(saved.messages.last?.unmatchedCitations, [9])
        let cited = try reopened.passages(of: lease).first { $0.ordinal == reference.ordinal }
        XCTAssertEqual(cited?.text.contains("1200 euros"), true)

        // No match in several files sends nothing. A removed file blocks the chat.
        reopened.assistantMode = .nvidia
        XCTAssertNil(reopened.askAssistant("zebra", including: .library([lease, decoy])))
        XCTAssertNotNil(reopened.error)
        XCTAssertEqual(sent.count, 1)
        XCTAssertNotNil(reopened.askAssistant("And then?", including: nil, continuing: id, workspace: scope))
        reopened.reconcile()
        XCTAssertEqual(sent.count, 2)
        try reopened.deleteSource(lease)
        XCTAssertNil(reopened.askAssistant("Again", including: nil, continuing: id, workspace: scope))
        XCTAssertEqual(sent.count, 2)
    }

    @MainActor func testOrdinaryChatSendsNoFileText() async throws {
        let store = MemoryStore()
        store.nvidia = "nvapi-fixture"
        var sent: [WorkerRequest] = []
        let chat = makeChat(store) { sent.append($0) }
        _ = await chat.importFiles([try write("Private.md", "PRIVATE-MARKER")])
        chat.assistantMode = .nvidia
        XCTAssertNotNil(chat.askAssistant("PRIVATE-MARKER?", including: nil))
        chat.reconcile()
        XCTAssertEqual(sent.last?.messages.map(\.text), ["PRIVATE-MARKER?"])
        chat.assistantMode = .demo
        XCTAssertNil(chat.askAssistant("Read it", including: .library(chat.libraryIDs)))
        XCTAssertEqual(sent.count, 1)
    }
}
