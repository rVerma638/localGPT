import Foundation
import Hummingbird

/// Rules for children's accounts, as a parent sets them and as the child sees them.
extension HomeServer {
    /// The rules and what they start as, so the page can offer to go back to that.
    private struct RulesView: Encodable {
        let id: UUID
        let name: String
        let rules: ChildRules
        let defaults: ChildRules
        /// Worked out from the birthday. The youngest it can be when only the year or month is known.
        let age: Int?
        let providers: [ProviderForChildren]
    }

    /// A provider as a parent chooses it for children, with the note to read first.
    private struct ProviderForChildren: Encodable {
        struct Model: Encodable {
            let id: String
            let label: String
            /// It looks things up on the web by itself, so it needs internet turned on in the rules.
            let searchesWeb: Bool
        }
        let id: UUID
        let name: String
        let terms: ProviderTerms
        let fingerprint: String
        /// Nil until a parent has confirmed the note as it reads now.
        let confirmed: TermsConfirmation?
        /// Those that are turned on in this home.
        let models: [Model]
    }

    private func forChildren(_ provider: Provider) throws -> ProviderForChildren {
        let terms = ProviderTerms.of(provider)
        return ProviderForChildren(id: provider.id, name: provider.name, terms: terms, fingerprint: terms.fingerprint,
                                   confirmed: try store.confirmation(of: provider),
                                   models: try store.models(of: provider.id).filter(\.enabled).map {
                                       .init(id: $0.id, label: $0.label, searchesWeb: ProviderRules.searchesWeb($0.id))
                                   })
    }

    /// What a child is told about their own account. Whatever isn't here is between the parents and Home.
    private struct OwnRules: Encodable {
        struct Shown: Encodable {
            let deletesChats: Bool
            let internet: Bool
        }
        /// Nil for anyone who isn't a child.
        let rules: Shown?
    }

    func checkChildAccounts(_ role: Role?) throws {
        guard role != .child || childAccounts else { throw HomeError.noChildAccounts }
    }

    private func rulesView(_ id: UUID, for parent: Account) throws -> Response {
        let (child, rules) = try store.child(id, for: parent.id)
        return try Self.json(RulesView(id: child.id, name: child.name, rules: rules, defaults: ChildRules(),
                                       age: rules.born?.age(on: Date()),
                                       providers: try store.providers().map(forChildren)))
    }

    func addChildren(to router: Router<BasicRequestContext>) {
        router.get("/api/rules") { request, _ in
            let rules = try self.store.rules(for: try self.account(request))
            return try Self.json(OwnRules(rules: rules.map { .init(deletesChats: $0.deletesChats, internet: $0.internet) }))
        }
        router.get("/api/admin/people/:id/rules") { request, context in
            try self.rulesView(try Self.id(context), for: try self.admin(request))
        }

        /// Only what is named changes, so a page that doesn't know a setting can't reset it.
        struct Change: Decodable {
            struct Born: Decodable {
                /// Without a year, the birthday is taken away.
                let year: Int?
                let month: Int?
                let day: Int?
            }
            let born: Born?
            let deletesChats: Bool?
            /// All of them. What isn't listed is no longer allowed.
            let models: [ModelChoice]?
            let internet: Bool?
        }
        router.patch("/api/admin/people/:id/rules") { request, context in
            let form = try await self.adminForm(Change.self, request)
            let parent = try self.admin(request), id = try Self.id(context)
            let born = form.born.flatMap { born in born.year.map { Birthday(year: $0, month: born.month, day: born.day) } }
            guard born?.isPossible(on: Date()) != false else {
                throw HomeError.invalid("Enter the year the child was born. The month and day are optional.")
            }
            try self.store.changeRules(of: id, by: parent.id) { rules in
                if form.born != nil { rules.born = born }
                if let deletesChats = form.deletesChats { rules.deletesChats = deletesChats }
                if let internet = form.internet { rules.internet = internet }
                if let models = form.models {
                    let unique = models.reduce(into: [ModelChoice]()) { if !$0.contains($1) { $0.append($1) } }
                    for new in unique where !rules.models.contains(new) { try self.store.checkOffered(new) }
                    rules.models = unique
                }
            }
            return try self.rulesView(id, for: parent)
        }

        struct Confirmation: Decodable {
            /// The one the page showed, so nobody confirms a note they didn't see.
            let fingerprint: String
        }
        router.put("/api/admin/providers/:id/children") { request, context in
            let form = try await self.adminForm(Confirmation.self, request)
            let id = try Self.id(context)
            try self.store.confirmTerms(of: id, fingerprint: form.fingerprint, by: try self.admin(request).id)
            return try Self.json(try self.forChildren(try self.store.provider(id)))
        }
        router.delete("/api/admin/providers/:id/children") { request, context in
            let id = try Self.id(context)
            try self.store.withdrawTerms(of: id, by: try self.admin(request).id)
            return try Self.json(try self.forChildren(try self.store.provider(id)))
        }
    }
}
