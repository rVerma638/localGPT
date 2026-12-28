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
    }

    /// What a child is told about their own account. Whatever isn't here is between the parents and Home.
    private struct OwnRules: Encodable {
        struct Shown: Encodable {
            let deletesChats: Bool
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
                                       age: rules.born?.age(on: Date())))
    }

    func addChildren(to router: Router<BasicRequestContext>) {
        router.get("/api/rules") { request, _ in
            let rules = try self.store.rules(for: try self.account(request))
            return try Self.json(OwnRules(rules: rules.map { .init(deletesChats: $0.deletesChats) }))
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
            }
            return try self.rulesView(id, for: parent)
        }
    }
}
