import Foundation
import Hummingbird

/// Parents can read a child's chats, and change nothing in them. The child's page says that they can.
extension HomeStore {
    private static func sinceName(_ child: UUID) -> String { "child-since/" + child.uuidString }

    /// An adult's chats stay private when the account becomes a child's, so nobody can read them by changing a role.
    /// Call it inside `locked`.
    func startChildChats(of person: UUID, now: Date = Date()) throws { try save(now, Self.sinceName(person)) }

    /// Nil when the account was a child's from the start.
    func childSince(_ child: UUID) throws -> Date? { try db.locked { try saved(Date.self, Self.sinceName(child)) } }

    /// The chats that a parent may read, and how many were left out because they started before the account was a child's.
    func chatsToRead(of child: UUID, for parent: UUID) throws -> (store: ChatStore, chats: [ChatSummary], older: Int) {
        let account = try self.child(child, for: parent).account, since = try childSince(child)
        let store = try chats(of: account), all = try store.chats()
        guard let since else { return (store, all, 0) }
        let begun = try store.begun()
        let readable = all.filter { begun[$0.id].map { $0 > since } == true }
        return (store, readable, all.count - readable.count)
    }
}

extension ChatStore {
    /// When the first message of each chat was written.
    func begun() throws -> [UUID: Date] {
        try db.locked {
            Dictionary(uniqueKeysWithValues: try db.rows("SELECT chat_id, min(created) FROM message GROUP BY chat_id") {
                (try $0.uuid(0), Date(timeIntervalSince1970: TimeInterval($0.int(1))))
            })
        }
    }
}

extension HomeServer {
    private struct ChildChats: Encodable {
        let chats: [ChatSummary]
        /// Written before the account was a child's. They stay private.
        let older: Int
    }

    private struct ChildChat: Encodable {
        let chat: ChatSummary
        let messages: [ChatMessage]
    }

    func addChildChats(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/people/:id/chats") { request, context in
            let found = try self.store.chatsToRead(of: try Self.id(context), for: try self.admin(request).id)
            return try Self.json(ChildChats(chats: found.chats, older: found.older))
        }
        router.get("/api/admin/people/:id/chats/:chat") { request, context in
            let found = try self.store.chatsToRead(of: try Self.id(context), for: try self.admin(request).id)
            guard let id = context.parameters.get("chat").flatMap(UUID.init(uuidString:)), let chat = found.chats.first(where: { $0.id == id }) else {
                throw ChatStore.missing
            }
            return try Self.json(ChildChat(chat: chat, messages: try found.store.messages(in: id)))
        }
    }
}
