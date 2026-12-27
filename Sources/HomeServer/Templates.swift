import ChatCore
import Foundation
import Hummingbird

/// Text a person saved to use again in a message. It reaches a provider only when they send that message.
struct PromptTemplate: Encodable, Equatable {
    let id: UUID
    let name: String
    let text: String
}

/// Templates live beside the person's chats, in the file no other account opens.
extension ChatStore {
    static let templateLimit = 200
    private static let gone = HomeError.missing("This template has been removed.")

    private static func checked(_ name: String, _ text: String) throws -> (name: String, text: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...60).contains(name.count), !name.contains(where: \.isNewline) else {
            throw HomeError.invalid("Enter a name of up to 60 characters.")
        }
        guard text.contains(where: { !$0.isWhitespace }) else { throw HomeError.invalid("Write the template’s text first.") }
        guard text.utf8.count <= 20_000 else { throw HomeError.invalid("This template is too long.") }
        return (name, text)
    }

    func templates() throws -> [PromptTemplate] { try db.locked { try allTemplates() } }

    /// Call it inside `locked`.
    private func allTemplates() throws -> [PromptTemplate] {
        try db.rows("SELECT id, name, text FROM template ORDER BY name COLLATE NOCASE, rowid") {
            PromptTemplate(id: try $0.uuid(0), name: $0.text(1), text: $0.text(2))
        }
    }

    func addTemplate(name: String, text: String) throws -> [PromptTemplate] {
        let (name, text) = try Self.checked(name, text)
        return try db.locked {
            try db.transaction {
                guard try db.rows("SELECT count(*) FROM template", read: { $0.int(0) })[0] < Self.templateLimit else {
                    throw HomeError.invalid("You have \(Self.templateLimit) templates. Remove one first.")
                }
                try db.execute("INSERT INTO template VALUES (?, ?, ?)", [.text(UUID().uuidString), .text(name), .text(text)])
                return try allTemplates()
            }
        }
    }

    func changeTemplate(_ id: UUID, name: String, text: String) throws -> [PromptTemplate] {
        let (name, text) = try Self.checked(name, text)
        return try db.locked {
            try db.execute("UPDATE template SET name = ?, text = ? WHERE id = ?", [.text(name), .text(text), .text(id.uuidString)])
            guard db.changes == 1 else { throw Self.gone }
            return try allTemplates()
        }
    }

    func removeTemplate(_ id: UUID) throws -> [PromptTemplate] {
        try db.locked {
            try db.execute("DELETE FROM template WHERE id = ?", [.text(id.uuidString)])
            guard db.changes == 1 else { throw Self.gone }
            return try allTemplates()
        }
    }
}

extension HomeServer {
    func addTemplates(to router: Router<BasicRequestContext>) {
        struct Form: Decodable {
            let name: String
            let text: String
        }
        router.get("/api/templates") { request, _ in
            try Self.json(try self.store.chats(of: try self.account(request)).templates())
        }
        router.post("/api/templates") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(Form.self, request)
            // Access is checked again, because a slow request could outlast it.
            return try Self.json(try self.store.chats(of: try self.account(request)).addTemplate(name: form.name, text: form.text))
        }
        router.put("/api/templates/:id") { request, context in
            _ = try self.account(request)
            let form = try await Self.body(Form.self, request)
            return try Self.json(try self.store.chats(of: try self.account(request)).changeTemplate(try Self.id(context), name: form.name, text: form.text))
        }
        router.delete("/api/templates/:id") { request, context in
            try Self.json(try self.store.chats(of: try self.account(request)).removeTemplate(try Self.id(context)))
        }
    }
}
