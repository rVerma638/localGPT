import ChatCore
import CryptoKit
import Foundation

/// Invented localGPT.app data, in the app's own formats. It holds one of everything a move has to explain.
enum DesktopSample {
    static let key = Data(repeating: 6, count: 32)
    static let texts = ["Pack the blue kayak", "The kayak is packed.", "And the paddles?"]
    static let titles = ["Lake week.md", "Shed code", "Mornings at the lake"]
    static let instructions = "Answer like a lighthouse keeper."

    static func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let week = try KnowledgeSource(kind: .note, title: titles[0], bytes: Data("- [ ] renew the lake permit\n".utf8))
        let again = try KnowledgeSource(kind: .note, title: "Copy of " + titles[0], bytes: Data("- [ ] renew the lake permit\n".utf8))
        let fact = try KnowledgeSource(kind: .fact, title: titles[1], bytes: Data("The shed opens at nine.".utf8))
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), info: Data("localGPT/library/v1".utf8), outputByteCount: 32)
            .withUnsafeBytes { Data($0) }
        do {
            let library = try Library(file: folder.appendingPathComponent("library.v1.db"), key: derived)
            try library.add(week)
            try library.add(again)
            try library.add(fact)
        }

        func chat(_ mode: Mode, _ prompt: String, _ context: AssistantContext? = nil, unanswered: Bool = false) -> Conversation {
            var chat = Conversation(mode: mode, model: "sample-model", workspace: context)
            chat.append(prompt: prompt, reply: texts[1])
            if unanswered { chat.checkpoint(texts[2]) }
            return chat
        }
        let chats = [chat(.openAI, texts[0]), chat(.openAI, "A second question"), chat(.nvidia, "A third question", .library([week.id, UUID()])),
                     chat(.demo, "A fourth question", unanswered: true)]
        let action: [String: Any] = ["id": UUID().uuidString, "name": titles[2], "sourceIDs": [week.id.uuidString]]
        let ticket = UUID(), secret = Data(repeating: 8, count: 32), due = Date(timeIntervalSince1970: 1_767_268_800)
        let schedule: [String: Any] = ["id": ticket.uuidString, "action": action, "timing": try json(ScheduleTiming.daily(hour: 7, minute: 30, zoneID: "UTC")),
                                       "first": due.timeIntervalSinceReferenceDate, "secret": secret.base64EncodedString()]
        let history: [String: Any] = ["chats": try json(chats), "libraryModel": "sample-model", "adminInstructions": instructions,
                                      "actions": [action], "digest": schedule]
        try seal(try JSONSerialization.data(withJSONObject: history), key, "localGPT/history/v1").write(to: folder.appendingPathComponent("history.v1.enc"))

        let results = folder.appendingPathComponent("Digests/" + ticket.uuidString)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        let name = String(due.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + ".receipt"
        let report = try JSONSerialization.data(withJSONObject: ["due": due.timeIntervalSinceReferenceDate,
                                                                 "citations": [["sourceID": week.id.uuidString, "fingerprint": week.fingerprint, "line": 1]]])
        try seal(report, secret, "localGPT/digest/v1/\(ticket)/\(name)").write(to: results.appendingPathComponent(name))
        try Data("not a result".utf8).write(to: results.appendingPathComponent("damaged.receipt"))
    }

    private static func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    private static func seal(_ data: Data, _ key: Data, _ purpose: String) throws -> Data {
        try AES.GCM.seal(data, using: SymmetricKey(data: key), authenticating: Data(purpose.utf8)).combined!
    }
}
