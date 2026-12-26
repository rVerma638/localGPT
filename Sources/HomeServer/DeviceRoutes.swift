import Foundation
import Hummingbird

/// The settings of the private network, codes for new devices, and the list of devices.
extension HomeServer {
    private struct NetworkView: Encodable {
        let id: String
        let name: String
        let note: String
    }

    private struct AccessView: Encodable {
        let on: Bool
        let network: String
        let address: String
        let networks: [NetworkView]
    }

    private struct DeviceView: Encodable {
        let device: DeviceAccess.Device
        let person: String
        let isYours: Bool
        /// The one that asks.
        let isThis: Bool
    }

    private func trial() throws -> DeviceAccess {
        guard let devices else { throw HomeError.missing("Access from other devices isn’t available yet.") }
        return devices
    }

    private func view(_ settings: DeviceAccess.Settings) throws -> Response {
        try Self.json(AccessView(on: settings.on, network: settings.network, address: settings.address,
                                 networks: HouseholdNetworks.all.map { NetworkView(id: $0.id, name: $0.name, note: $0.note) }))
    }

    /// The door is already closed for these, so no new reply can start after the running ones are stopped.
    private func end(_ sessions: [Data], startedOn ids: [UUID]?) async throws {
        try store.endSessions(sessions)
        for chat in devices?.chats(startedOn: ids) ?? [] { await replies.stop(chat) }
    }

    /// Call it when a person's access has been turned off.
    func removeDevices(of person: UUID) async throws {
        guard let devices else { return }
        try devices.removeCode(of: person)
        let ids = try devices.devices().filter { $0.person == person }.map(\.id)
        try await end(try devices.remove(ids), startedOn: ids)
    }

    /// Notes which device started a reply, so removing the device stops it. Stops it at once if that happened meanwhile.
    func noteStart(of chat: UUID, _ request: Request) async {
        guard let devices else { return }
        devices.started(chat, on: DeviceAccess.current?.id)
        if DeviceAccess.current != nil, (try? account(request)) == nil { await replies.stop(chat) }
    }

    func addDevices(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/access") { request, _ in
            _ = try self.owner(request)
            return try self.view(try self.trial().settings())
        }

        struct Change: Decodable {
            let on: Bool
            let network: String?
            let address: String?
        }
        router.put("/api/admin/access") { request, _ in
            _ = try self.owner(request)
            let form = try await Self.body(Change.self, request)
            let owner = try self.owner(request), devices = try self.trial(), old = try devices.settings()
            guard let network = HouseholdNetworks.network(form.network ?? old.network) else {
                throw HomeError.invalid("Choose one of the listed networks.")
            }
            var settings = DeviceAccess.Settings(on: form.on, network: network.id, address: form.address ?? old.address)
            // Without an address it can only be off. Turning it off always works, whatever is saved.
            if settings.on || !settings.address.isEmpty, settings != DeviceAccess.Settings(on: false, network: old.network, address: old.address) {
                settings.address = try HouseholdNetworks.address(settings.address, on: network)
            }
            let ended = try devices.save(settings)
            if !settings.on || settings.network != old.network || settings.address != old.address { try await self.end(ended, startedOn: nil) }
            if settings.on, settings != old { try self.store.record(.devicesOn, by: owner, network.name) }
            if !settings.on, old.on { try self.store.record(.devicesOff, by: owner) }
            return try self.view(settings)
        }

        struct NewCode: Decodable {
            /// Someone else, when an admin makes the code.
            let person: UUID?
        }
        struct Code: Encodable {
            /// The secret part follows `#`, which browsers don't send or log.
            let link: String
            let expires: Date
        }
        router.post("/api/devices/code") { request, _ in
            _ = try self.account(request)
            let form = try await Self.body(NewCode.self, request)
            let actor = try self.account(request), devices = try self.trial(), settings = try devices.settings()
            guard settings.on else { throw HomeError.invalid("Turn on access from other devices first.") }
            let person = form.person ?? actor.id
            if person != actor.id {
                guard let found = try self.store.people().first(where: { $0.id == person }), found.status == .active,
                      PeopleRules.manages(actor, Account(id: found.id, name: found.name, role: found.role)) else { throw HomeError.notAllowed }
                guard found.role.canChat else { throw HomeError.childChat }
            } else {
                guard actor.role.canChat else { throw HomeError.childChat }
            }
            let made = try devices.makeCode(for: person)
            return try Self.json(Code(link: settings.address + "/#device=" + made.code, expires: made.expires))
        }

        struct Enrollment: Decodable {
            let code: String
            let name: String
            let password: String
            let device: String
        }
        struct Enrolled: Encodable {
            let account: Account
            let session: String
            /// Sent once. The page keeps it and sends it as `X-Home-Device`.
            let secret: String
        }
        router.post("/api/devices") { request, _ in
            let form = try await Self.body(Enrollment.self, request)
            let devices = try self.trial()
            let label = try ProviderRules.name(form.device)
            // First the code, so a stranger on the network can't make someone wait by guessing.
            let holder = try devices.holder(ofCode: form.code)
            guard let person = try self.store.people().first(where: { $0.id == holder }), let saved = try self.store.account(named: person.name),
                  form.password.count <= PasswordHash.lengths.upperBound else { throw DeviceAccess.wrongCode }
            try await self.signIns.begin(person.name)
            // The password is checked even when the name is wrong, so timing doesn't tell whose code it is.
            let matches = try saved.password.matches(form.password)
            guard matches, try self.store.account(named: form.name.trimmingCharacters(in: .whitespacesAndNewlines))?.account.id == holder,
                  saved.status == .active else { throw DeviceAccess.wrongCode }
            await self.signIns.succeeded(person.name)
            let made = try devices.enroll(code: form.code, name: label)
            do {
                let session = try self.startSession(for: saved.account, password: saved.password, on: made.caller)
                try self.store.record(.deviceAdded, by: saved.account, label)
                return try Self.json(Enrolled(account: saved.account, session: session, secret: made.secret))
            } catch {
                // Access or the password changed meanwhile, so nobody has the secret.
                try? self.store.endSessions(try devices.remove([made.device.id]))
                throw error
            }
        }

        router.get("/api/devices") { request, _ in
            let account = try self.account(request)
            let names = Dictionary(uniqueKeysWithValues: try self.store.people().map { ($0.id, $0.name) })
            return try Self.json(try self.trial().devices().filter { $0.person == account.id || account.role.managesHome }.map {
                DeviceView(device: $0, person: names[$0.person] ?? "", isYours: $0.person == account.id, isThis: $0.id == DeviceAccess.current?.id)
            })
        }
        router.delete("/api/devices/:id") { request, context in
            let account = try self.account(request), devices = try self.trial(), id = try Self.id(context)
            guard let device = try devices.devices().first(where: { $0.id == id }), device.person == account.id || account.role.managesHome else {
                throw HomeError.missing("This device was already removed.")
            }
            try await self.end(try devices.remove([id]), startedOn: [id])
            try self.store.record(.deviceRemoved, by: account, device.name)
            return Response(status: .noContent)
        }
    }
}
