import Foundation
import Hummingbird

/// Usage, monthly limits and the activity log.
extension HomeServer {
    private struct PersonUsage: Encodable {
        let id: UUID
        let name: String
        let used: Usage
        /// Tokens per month. Missing when there is no limit.
        let limit: Int?
        let models: [ModelUsage]
        /// Estimates, one for each currency. Empty when no price was entered.
        let costs: [Cost]
        /// Messages to models without a price. The estimates leave them out.
        let unpriced: Int
        let canLimit: Bool
    }

    private struct UsageView: Encodable {
        let month: Date
        let people: [PersonUsage]
    }

    private struct OwnUsage: Encodable {
        let used: Usage
        let limit: Int?
    }

    private func usageView(for actor: Account) throws -> Response {
        let people = try store.people().filter { $0.status != .invited }.map { person in
            let found = try store.usage(of: person.id)
            let manages = PeopleRules.manages(actor, Account(id: person.id, name: person.name, role: person.role))
            return PersonUsage(id: person.id, name: person.name, used: found.used, limit: found.limit, models: found.models,
                               costs: Cost.totals(found.models), unpriced: found.models.filter { $0.rate == nil }.reduce(0) { $0 + $1.usage.messages },
                               canLimit: manages || (person.id == actor.id && actor.role == .owner))
        }
        return try Self.json(UsageView(month: HomeStore.month(of: Date()), people: people))
    }

    func addLedger(to router: Router<BasicRequestContext>) {
        router.get("/api/usage") { request, _ in
            let found = try self.store.usage(of: try self.account(request).id)
            return try Self.json(OwnUsage(used: found.used, limit: found.limit))
        }
        router.get("/api/admin/usage") { request, _ in
            try self.usageView(for: try self.admin(request))
        }

        struct Limit: Decodable {
            let tokens: Int?
        }
        router.put("/api/admin/people/:id/limit") { request, context in
            let form = try await self.adminForm(Limit.self, request)
            guard form.tokens.map({ (0...1_000_000_000_000).contains($0) }) ?? true else {
                throw HomeError.invalid("Enter a limit of 0 or more.")
            }
            let actor = try self.admin(request)
            try self.store.setLimit(form.tokens, of: try Self.id(context), by: actor.id)
            return try self.usageView(for: actor)
        }
        router.get("/api/admin/activity") { request, _ in
            _ = try self.admin(request)
            return try Self.json(try self.store.events())
        }
    }

    /// Access is checked again as the message is booked, because it can end while a form is still arriving.
    func bill(_ request: Request, _ account: Account, provider: Provider, model: String, project: UUID? = nil, checking: Bool = false) -> ReplyBill {
        let store = self.store
        return ReplyBill(reserve: { bytes, output in
            guard let now = Self.session(request).flatMap({ try? store.account(session: $0) }) else { throw HomeError.signIn }
            try self.checkMayAsk(now)
            // An adult who was just made a child would otherwise ask without a child's check.
            guard now.role.canChat == account.role.canChat else { throw HomeError.childChat }
            if let project { try store.checkMember(account.id, of: project) }
            return try store.reserve(for: account.id, provider: provider, model: model, bytes: bytes, output: output, checking: checking)
        }, settle: { entry, outcome in
            // If this can't be saved, the estimate stays, so usage is never lost.
            try? store.settle(entry, outcome)
        }, refusal: {
            // Saving the chat can wait for a backup, and a parent can change the rules meanwhile.
            do {
                try store.db.locked { try store.checkChild(account.id, ModelChoice(provider: provider.id, model: model), booked: true, now: Date()) }
            } catch HomeError.signIn {
                // Turning access off stops the reply by itself, and says so.
                return nil
            } catch {
                return (error as? HomeError ?? .storage).localizedDescription
            }
            return nil
        })
    }
}
