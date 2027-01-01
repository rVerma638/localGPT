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
    private func same(_ person: Account, _ request: Request) throws -> Account {
        let now = try reader(request)
        guard now.id == person.id else { throw HomeError.signIn }
        return now
    }

    private static func connector(_ context: BasicRequestContext) throws -> String {
        guard let id = context.parameters.get("id") else { throw Connections.unknown }
        return id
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
        router.get("/api/connections/:id/playlists") { request, context in
            let person = try self.reader(request)
            let reading = try await self.connections.playlists(try Self.connector(context), for: person.id)
            try self.same(person, request)
            return try Self.json(reading)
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
    }
}
