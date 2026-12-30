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
        let time: ChildStanding
        /// What each topic is called.
        let topicTitles: [String: String]
        struct Preset: Encodable {
            let name: String
            let ages: String
            let values: ChildPreset.Values
        }
        let presets: [Preset]
        /// Fits the child's age better than the one in use. A parent applies it or turns it down.
        let suggested: String?
        /// Helplines to pick from.
        let helplines: [ChildHelp.Line]
        /// When Home sends no alert, for the page to show beside the alerts.
        let alertNote: String
        /// What is wrong in the file with the words for children. Home then uses the last good version.
        let guideProblem: String?
    }

    /// A child in the list that parents look at, so a wish for more time is found.
    private struct ChildView: Encodable {
        let id: UUID
        let name: String
        let time: ChildStanding
        /// Questions and alerts that no parent has looked at.
        let waiting: Int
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
            /// The page says so. A date means that chats from before it stay private.
            let parentsReadChats = true
            let parentsReadChatsSince: Date?
            /// Whether parents are told when the child seems to need help. The page says so.
            let alerts: Bool
            /// The emergency number and helpline that the parents want shown.
            let emergency: String?
            let helpline: ChildHelp.Line?
            /// Questions that a parent allowed since, to ask again with one click.
            let allowed: [Allowed]
        }
        struct Allowed: Encodable {
            let id: UUID
            let chat: UUID
            let question: String
        }
        /// Nil for anyone who isn't a child.
        let rules: Shown?
        let time: ChildStanding?
    }

    func checkChildAccounts(_ role: Role?) throws {
        guard role != .child || childAccounts else { throw HomeError.noChildAccounts }
    }

    private func rulesView(_ id: UUID, for parent: Account) throws -> Response {
        let (child, rules) = try store.child(id, for: parent.id), guide = store.guide
        return try Self.json(RulesView(id: child.id, name: child.name, rules: guide.completed(rules), defaults: guide.completed(guide.startingRules),
                                       age: rules.born?.age(on: Date()),
                                       providers: try store.providers().map(forChildren), time: try store.standing(of: id),
                                       topicTitles: Dictionary(uniqueKeysWithValues: guide.topics.map { ($0.id, $0.title) }),
                                       presets: guide.presets.map { .init(name: $0.name, ages: guide.ages(of: $0), values: $0.values) }, suggested: rules.suggestion(now: Date(), guide),
                                       helplines: guide.helplines, alertNote: guide.text(.settings), guideProblem: guideProblem))
    }

    private func ownRules(_ account: Account) throws -> Response {
        guard let rules = try store.rules(for: account) else { return try Self.json(OwnRules(rules: nil, time: nil)) }
        return try Self.json(OwnRules(rules: .init(deletesChats: rules.deletesChats, internet: rules.internet,
                                                   parentsReadChatsSince: try store.childSince(account.id), alerts: rules.alerts,
                                                   emergency: store.guide.number(rules.help), helpline: rules.help.line,
                                                   allowed: try store.notices(of: account.id).filter { $0.state == .allowed }.map { .init(id: $0.id, chat: $0.chat, question: $0.question) }),
                                      time: try store.standing(of: account.id)))
    }

    func addChildren(to router: Router<BasicRequestContext>) {
        router.get("/api/rules") { request, _ in
            try self.ownRules(try self.account(request))
        }
        router.post("/api/rules/more-time") { request, _ in
            let account = try self.account(request)
            guard account.role == .child else { throw HomeError.invalid("Only a child’s account has rules about time.") }
            try self.store.askForMore(account.id)
            return try self.ownRules(account)
        }
        router.get("/api/admin/children") { request, _ in
            _ = try self.admin(request)
            let children = try self.store.people().filter { $0.role == .child }
            return try Self.json(try children.map { ChildView(id: $0.id, name: $0.name, time: try self.store.standing(of: $0.id),
                                                                waiting: try self.store.notices(of: $0.id).filter { $0.state == .waiting }.count) })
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
            let hours: ChildHours?
            let daily: ChildDaily?
            let paused: Bool?
            /// Only the topics that change.
            let topics: [String: TopicLevel]?
            let voice: ChildVoice?
            let alerts: Bool?
            /// Fills in its values first, so others in the same request win.
            let preset: String?
            /// Turns down a suggestion.
            let keptFrom: String?
            struct Helpline: Decodable {
                /// Without a name and contact, none is shown.
                let name: String?
                let contact: String?
            }
            let helpline: Helpline?
            let emergency: ChildHelp.Emergency?
        }
        router.patch("/api/admin/people/:id/rules") { request, context in
            let form = try await self.adminForm(Change.self, request)
            let parent = try self.admin(request), id = try Self.id(context)
            let born = form.born.flatMap { born in born.year.map { Birthday(year: $0, month: born.month, day: born.day) } }
            guard born?.isPossible(on: Date()) != false else {
                throw HomeError.invalid("Enter the year the child was born. The month and day are optional.")
            }
            guard form.hours?.isPossible != false else { throw HomeError.invalid("Enter hours for each day, or none, with an end after the start.") }
            try self.store.refreshGuide()
            let guide = self.store.guide
            let preset = form.preset.flatMap { guide.preset($0) }
            guard form.preset == nil || preset != nil else { throw HomeError.invalid("Home doesn’t know this preset. Reload the page.") }
            guard form.topics?.keys.allSatisfy({ id in guide.topics.contains { $0.id == id } }) != false else { throw HomeError.invalid("Home doesn’t know one of these topics. Reload the page.") }
            guard form.daily?.isPossible != false else { throw HomeError.invalid("Enter a limit for the day of 0 or more, or none.") }
            let line = form.helpline.flatMap { line in line.name == nil && line.contact == nil ? nil : ChildHelp.Line(name: line.name ?? "", contact: line.contact ?? "") }
            guard line?.isPossible != false else { throw HomeError.invalid("Enter the helpline’s name and how to reach it, each in up to 80 characters.") }
            guard form.emergency?.isPossible != false else { throw HomeError.invalid("Enter an emergency number of up to 20 characters.") }
            try self.store.changeRules(of: id, by: parent.id) { rules in
                if form.born != nil { rules.setBorn(born, now: Date(), guide) }
                if let preset { rules.fill(from: preset) }
                if let keptFrom = form.keptFrom { rules.keptFrom = keptFrom }
                if let deletesChats = form.deletesChats { rules.deletesChats = deletesChats }
                if let internet = form.internet { rules.internet = internet }
                if let hours = form.hours { rules.hours = hours }
                if let daily = form.daily { rules.daily = daily }
                if let paused = form.paused { rules.paused = paused }
                if let topics = form.topics { rules.topics.merge(topics) { $1 } }
                if let voice = form.voice { rules.voice = voice }
                if let alerts = form.alerts { rules.alerts = alerts }
                if form.helpline != nil { (rules.help.line, rules.help.decided) = (line, true) }
                // The guide's own number stays tied to the guide.
                if let emergency = form.emergency { rules.help.emergency = emergency == guide.emergency ? nil : emergency }
                if let models = form.models {
                    let unique = models.reduce(into: [ModelChoice]()) { if !$0.contains($1) { $0.append($1) } }
                    for new in unique where !rules.models.contains(new) { try self.store.checkOffered(new) }
                    rules.models = unique
                }
            }
            // The change is saved first, so no new reply can start after these are stopped.
            if form.paused == true { await self.replies.stopAll(of: id) }
            return try self.rulesView(id, for: parent)
        }

        struct Answer: Decodable {
            /// Nil for no.
            let minutes: Int?
        }
        router.put("/api/admin/people/:id/more-time") { request, context in
            let form = try await self.adminForm(Answer.self, request)
            let parent = try self.admin(request), id = try Self.id(context)
            guard form.minutes.map(MoreTime.range.contains) != false else {
                throw HomeError.invalid("Give between \(MoreTime.range.lowerBound) and \(MoreTime.range.upperBound) minutes.")
            }
            try self.store.giveMore(form.minutes, to: id, by: parent.id)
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
