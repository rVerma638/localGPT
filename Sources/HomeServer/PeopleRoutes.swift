import Foundation
import Hummingbird

/// Invitations, roles, access and passwords.
extension HomeServer {
    /// What an admin's page needs to know about one person, and which controls to offer.
    private struct PersonView: Encodable {
        let person: Person
        let isYou: Bool
        let canManage: Bool
        let canChangeRole: Bool
    }

    private struct PeopleView: Encodable {
        let people: [PersonView]
        let canInviteAdmins: Bool
        let canInviteChildren: Bool
        /// The secret part of a new link, sent once to the admin who asked for it.
        var link: String?
        var linkFor: UUID?
    }

    private func peopleView(for actor: Account, link: (id: UUID, link: String)? = nil) throws -> Response {
        let people = try store.people().map { person in
            let account = Account(id: person.id, name: person.name, role: person.role)
            let manages = PeopleRules.manages(actor, account)
            return PersonView(person: person, isYou: person.id == actor.id, canManage: manages,
                              canChangeRole: manages && actor.role == .owner)
        }
        return try Self.json(PeopleView(people: people, canInviteAdmins: PeopleRules.grants(actor, .admin),
                                        canInviteChildren: childAccounts,
                                        link: link?.link, linkFor: link?.id))
    }

    static func newPassword(_ text: String) throws -> PasswordHash {
        guard PasswordHash.lengths.contains(text.count) else {
            throw HomeError.invalid("Use a password of at least \(PasswordHash.lengths.lowerBound) characters.")
        }
        return try PasswordHash(text)
    }

    /// Checks the password of someone who is already signed in, with the same waits as signing in.
    func confirm(_ password: String, of account: Account) async throws -> PasswordHash {
        guard let saved = try store.account(named: account.name)?.password else { throw HomeError.signIn }
        try await confirmations.begin(account.id.uuidString)
        guard password.count <= PasswordHash.lengths.upperBound, try saved.matches(password) else {
            throw HomeError.invalid("Your current password isn’t right.")
        }
        await confirmations.succeeded(account.id.uuidString)
        return saved
    }

    func addPeople(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/people") { request, _ in
            try self.peopleView(for: try self.admin(request))
        }

        struct Invitation: Decodable {
            let name: String
            let role: Role
        }
        router.post("/api/admin/people") { request, _ in
            let form = try await self.adminForm(Invitation.self, request)
            let actor = try self.admin(request)
            try self.checkChildAccounts(form.role)
            let link = try self.store.invite(name: try ProviderRules.name(form.name), role: form.role, by: actor.id)
            return try self.peopleView(for: actor, link: link)
        }

        struct Change: Decodable {
            let role: Role?
            let access: Bool?
        }
        router.patch("/api/admin/people/:id") { request, context in
            let form = try await self.adminForm(Change.self, request)
            let actor = try self.admin(request)
            let id = try Self.id(context)
            try self.checkChildAccounts(form.role)
            // Left over when Home stopped in the middle of an earlier change. They must not come back with this one.
            if try !self.store.canUseDevices(id) { try await self.removeDevices(of: id) }
            if let role = form.role {
                try self.store.setRole(role, of: id, by: actor.id)
                // What an adult had asked for doesn't go on for a child.
                if role == .child {
                    await self.replies.stopAll(of: id)
                    try self.connections.unlinkAll(of: id)
                    try await self.removeDevices(of: id)
                }
            }
            if let access = form.access {
                try self.store.setAccess(access, of: id, by: actor.id)
                // The change is saved first, so no new reply can start after these are stopped.
                if !access {
                    await self.replies.stopAll(of: id)
                    try self.connections.unlinkAll(of: id)
                    try await self.removeDevices(of: id)
                }
            }
            return try self.peopleView(for: actor)
        }
        router.post("/api/admin/people/:id/link") { request, context in
            let actor = try self.admin(request)
            let id = try Self.id(context)
            return try self.peopleView(for: actor, link: (id, try self.store.newLink(for: id, by: actor.id)))
        }
        router.delete("/api/admin/people/:id") { request, context in
            let actor = try self.admin(request)
            try self.store.cancelInvitation(try Self.id(context), by: actor.id)
            return try self.peopleView(for: actor)
        }

        // The link's secret travels in the body, because addresses end up in histories and logs.
        struct Link: Decodable {
            let code: String
        }
        struct Holder: Encodable {
            let name: String
            let isNew: Bool
        }
        router.post("/api/join/check") { request, _ in
            let (account, isNew) = try self.store.holder(ofLink: try await Self.body(Link.self, request).code)
            return try Self.json(Holder(name: account.name, isNew: isNew))
        }

        struct Join: Decodable {
            let code: String
            let password: String
        }
        router.post("/api/join") { request, _ in
            let form = try await Self.body(Join.self, request)
            // Checked before the slow hash, so made-up links cost little.
            _ = try self.store.holder(ofLink: form.code)
            let password = try Self.newPassword(form.password)
            let account = try self.store.useLink(form.code, password: password)
            await self.signIns.succeeded(account.name)
            return try self.signedIn(account, password: password)
        }

        struct PasswordChange: Decodable {
            let current: String
            let new: String
        }
        router.post("/api/password") { request, _ in
            let form = try await Self.body(PasswordChange.self, request)
            let account = try self.account(request)
            guard let session = Self.session(request) else { throw HomeError.signIn }
            let old = try await self.confirm(form.current, of: account)
            try self.store.changePassword(of: account.id, from: old, to: try Self.newPassword(form.new), keeping: session)
            return Response(status: .noContent)
        }

        struct Recovery: Encodable {
            let exists: Bool
        }
        router.get("/api/recovery") { request, _ in
            guard try self.account(request).role == .owner else { throw HomeError.notYours }
            return try Self.json(Recovery(exists: try self.store.hasRecoveryCode()))
        }

        struct NewCode: Decodable {
            let current: String
        }
        router.post("/api/recovery") { request, _ in
            let form = try await Self.body(NewCode.self, request)
            let account = try self.account(request)
            guard account.role == .owner else { throw HomeError.notYours }
            let password = try await self.confirm(form.current, of: account)
            return try Self.json(["code": try self.store.makeRecoveryCode(by: account.id, password: password)])
        }
        router.post("/api/recovery/use") { request, _ in
            let form = try await self.adminForm(Link.self, request)
            return try Self.json(try self.store.takeOver(try self.admin(request).id, code: form.code))
        }
        router.delete("/api/sessions/others") { request, _ in
            let account = try self.account(request)
            guard let session = Self.session(request) else { throw HomeError.signIn }
            try self.store.endOtherSessions(of: account.id, keeping: session)
            return Response(status: .noContent)
        }
    }
}
