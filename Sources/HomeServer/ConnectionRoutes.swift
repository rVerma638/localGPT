import Foundation
import Hummingbird

/// A person's own connections to outside services. Who someone is always comes from their session, so there is no address
/// with which anyone, the owner included, could see or use another person's connection.
extension HomeServer {
    private struct ConnectionsView: Encodable {
        let connections: [Connections.View]
        /// Whether this person turns connectors on and off for the home.
        let canManage: Bool
    }

    /// Asks for the person again at the end, because looking at the services takes time.
    private func connectionsView(_ request: Request) async throws -> Response {
        let person = try reader(request)
        let list = try await connections.list(for: person.id)
        return try Self.json(ConnectionsView(connections: list, canManage: try same(person, request).role == .owner))
    }

    /// The person as they are now. Fails if they signed out, lost access or became a child since.
    @discardableResult
    func same(_ person: Account, _ request: Request) throws -> Account {
        let now = try reader(request)
        guard now.id == person.id else { throw HomeError.signIn }
        return now
    }

    private static func connector(_ context: BasicRequestContext) throws -> String {
        guard let id = context.parameters.get("id") else { throw Connections.unknown }
        return id
    }

    /// What someone picked for a question. Only an adult on the Mac can, like everything else here.
    func services(_ ids: [String], for account: Account, _ request: Request) throws -> [ChatService] {
        guard !ids.isEmpty else { return [] }
        guard account.role.canChat else { throw HomeError.childChat }
        let host = (request.head.authority ?? "").split(separator: ":", maxSplits: 1).first.map { $0.lowercased() }
        guard host == "127.0.0.1" || host == "localhost" else { throw HomeError.macOnly }
        guard ids.count <= ToolDesk.services, Set(ids).count == ids.count else { throw HomeError.invalid("Choose up to \(ToolDesk.services) connections for a question.") }
        let services = try connections.services(ids, for: account.id)
        guard services.reduce(0, { $0 + $1.tools.count }) <= ToolDesk.tools else { throw HomeError.invalid("These connections have too many tools for one question. Choose fewer.") }
        return services
    }

    func addConnections(to router: Router<BasicRequestContext>) {
        router.get("/api/connections") { request, _ in try await self.connectionsView(request) }

        struct Consent: Decodable {
            let consent: Bool
        }
        router.post("/api/connections/:id/link") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Consent.self, request)
            let person = try self.reader(request), id = try Self.connector(context)
            _ = try self.connections.name(of: id)
            guard form.consent else { throw HomeError.invalid("Nothing was connected, because you didn’t agree to it.") }
            try await self.connections.link(id, for: person.id) { try self.same(person, request) }
            return try await self.connectionsView(request)
        }
        router.delete("/api/connections/:id/link") { request, context in
            try self.connections.unlink(try Self.connector(context), for: try self.reader(request).id)
            return try await self.connectionsView(request)
        }
        router.get("/api/connections/:id/tools/:tool") { request, context in
            let person = try self.reader(request)
            guard let tool = context.parameters.get("tool") else { throw Connections.unknown }
            let reading = try await self.connections.read(tool, from: try Self.connector(context), for: person.id)
            try self.same(person, request)
            return try Self.json(reading)
        }

        struct Answer: Decodable {
            let allow: Bool
        }
        router.post("/api/chats/:id/tools/:question") { request, context in
            _ = try self.reader(request)
            let form = try await Self.body(Answer.self, request)
            let chat = try self.store.chats(of: try self.reader(request)).chat(try Self.id(context))
            guard let question = context.parameters.get("question").flatMap(UUID.init(uuidString:)), await self.replies.answer(question, allow: form.allow, in: chat.id) else {
                throw HomeError.busy("Home isn’t waiting for this answer any more.")
            }
            return Response(status: .noContent)
        }

        struct Change: Decodable {
            let enabled: Bool
        }
        router.put("/api/admin/connections/:id") { request, context in
            _ = try self.owner(request)
            let form = try await Self.body(Change.self, request)
            let owner = try self.owner(request), id = try Self.connector(context), name = try self.connections.name(of: id)
            if try self.connections.turn(id, on: form.enabled) { try self.store.record(form.enabled ? .connectionOn : .connectionOff, by: owner, name) }
            return try await self.connectionsView(request)
        }

        struct Check: Decodable {
            let kind: String
            let address: String
        }
        struct New: Decodable {
            let name: String
            let kind: String
            let address: String
            let tools: [String]
            /// Each one as the check gave it, so the owner can't agree to something else than they saw.
            let chatTools: [ChatTool]?
        }
        router.get("/api/admin/connections") { request, _ in
            _ = try self.owner(request)
            return try self.definitionsView()
        }
        router.post("/api/admin/connections/check") { request, _ in
            _ = try self.owner(request)
            let form = try await Self.body(Check.self, request)
            _ = try self.owner(request)
            let tools = try await self.connections.tools(form.kind, form.address)
            _ = try self.owner(request)
            return try Self.json(["tools": tools])
        }
        router.post("/api/admin/connections") { request, _ in
            _ = try self.owner(request)
            let form = try await Self.body(New.self, request)
            _ = try self.owner(request)
            let name = try ProviderRules.name(form.name)
            try await self.connections.add(name: name, kind: form.kind, address: form.address, tools: form.tools, chat: form.chatTools ?? []) { _ = try self.owner(request) }
            try self.store.record(.connectionAdded, by: try self.owner(request), name)
            return try self.definitionsView()
        }
        router.delete("/api/admin/connections/:id") { request, context in
            let owner = try self.owner(request)
            try self.store.record(.connectionRemoved, by: owner, try self.connections.remove(try Self.connector(context)))
            return try self.definitionsView()
        }
    }

    private struct DefinitionView: Encodable {
        let definition: Connections.Definition
        /// How many people turning it off or removing it affects.
        let people: Int
    }

    private struct DefinitionsView: Encodable {
        let connections: [DefinitionView]
        let kinds: [String]
    }

    private func definitionsView() throws -> Response {
        try Self.json(DefinitionsView(connections: try connections.definitions().map { DefinitionView(definition: $0, people: try connections.people(on: $0.id)) },
                                      kinds: connections.kindNames))
    }
}
