import ChatCore
import CryptoKit
import Foundation

// Only the desktop writes chat history. A ticket and its secret live inside that
// encrypted history until the worker's single terminal receipt is merged.
struct JobTicket: Codable, Equatable, Sendable {
    let id: UUID
    let chatID: UUID
    let messageID: UUID
    let expires: Date
    private let secret: Data
    private let isolated: Bool

    init(chatID: UUID, messageID: UUID, isolated: Bool = false, now: Date = Date()) {
        id = UUID()
        self.chatID = chatID
        self.messageID = messageID
        self.isolated = isolated
        expires = now.addingTimeInterval(180)
        secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func storageRoot(isolated: Bool) -> URL {
        let base = isolated ? FileManager.default.temporaryDirectory :
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("localGPT", isDirectory: true)
    }

    var directory: URL {
        Self.storageRoot(isolated: isolated).appendingPathComponent("Jobs/" + id.uuidString, isDirectory: true)
    }

    private var receipt: URL { directory.appendingPathComponent("receipt") }
    private var binding: Data { Data("localGPT/job/v1/\(id)/\(chatID)/\(messageID)".utf8) }
    private var key: SymmetricKey { SymmetricKey(data: secret) }

    enum Outcome: Codable, Equatable {
        case answer(String)
        case failed(String)
        case stopped
        case expired
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func claim() throws {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("claimed"),
                                                withIntermediateDirectories: false)
    }

    // Creating a child of the claim requires the job to still exist. A stop
    // already merged by the GUI removes that parent and closes admission too.
    func admit() throws {
        let claim = directory.appendingPathComponent("claimed")
        try FileManager.default.createDirectory(at: claim.appendingPathComponent("dispatch"),
                                                withIntermediateDirectories: false)
        guard try read() == nil, FileManager.default.fileExists(atPath: claim.path),
              Date() < expires else { throw CancellationError() }
    }

    func read() throws -> Outcome? {
        let bytes: Data
        do { bytes = try Data(contentsOf: receipt) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        let box = try AES.GCM.SealedBox(combined: bytes)
        let payload = try AES.GCM.open(box, using: key, authenticating: binding)
        return try JSONDecoder().decode(Outcome.self, from: payload)
    }

    // link(2) creates the final name exclusively. Stop and completion can race,
    // but neither can replace a receipt the other has already published.
    func publish(_ result: Outcome) throws {
        let payload = try JSONEncoder().encode(result)
        let sealed = try AES.GCM.seal(payload, using: key, authenticating: binding)
        guard let bytes = sealed.combined else { throw CocoaError(.fileWriteUnknown) }
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if link(temporary.path, receipt.path) != 0, errno != EEXIST {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func cleanUp() {
        // Withdraw the entire job atomically. A late worker must never see its
        // claim still present after a stop receipt disappears during cleanup.
        let retired = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard rename(directory.path, retired.path) == 0 else { return }
        try? FileManager.default.removeItem(at: retired)
    }
}

// This envelope travels through a private pipe only. It is never serialized to disk.
struct WorkerRequest: Codable, Sendable {
    let ticket: JobTicket
    let mode: Mode
    let model: String
    let messages: [Message]
    let credential: String?
    var instructions: String? = nil

    static func run() async {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard input.count <= 2 * 1024 * 1024,
              let request = try? JSONDecoder().decode(Self.self, from: input) else { return }
        await request.execute()
    }

    func execute() async {
        do {
            try ticket.claim()
            guard try ticket.read() == nil else { return }
            guard Date() < ticket.expires else { try ticket.publish(.expired); return }
        } catch { return }

        let work = Task {
            do {
                let answer = try await respond()
                try Task.checkCancellation()
                guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try ticket.publish(Date() < ticket.expires ? .answer(answer) : .expired)
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? LocalizedError)?.errorDescription ??
                    "No reply could be verified. Check before sending again."
                try? ticket.publish(.failed(reason))
            }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            do {
                if try ticket.read() != nil || !FileManager.default.fileExists(atPath: ticket.directory.path) { break }
                if Date() >= ticket.expires { try ticket.publish(.expired); break }
            } catch { break }
        }
        work.cancel()
    }

    private func respond() async throws -> String {
        try Task.checkCancellation()
        try ticket.admit()
        switch mode {
        case .demo:
            try await Task.sleep(for: .seconds(6))
            guard let prompt = messages.last else { throw CocoaError(.fileReadCorruptFile) }
            return Conversation.demoReply(to: prompt.text, history: Array(messages.dropLast()))
        case .nvidia:
            return try await Nemotron.reply(messages: messages, model: model, key: credential ?? "", instructions: instructions)
        case .openAI:
            return try await OpenAI.reply(messages: messages, model: model, key: credential ?? "", instructions: instructions)
        }
    }
}
