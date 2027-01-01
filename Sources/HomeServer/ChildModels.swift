import CryptoKit
import Foundation

/// What a provider's published terms say about children, in short. A parent reads it before children's questions go
/// there. It is a warning and not a block, because the choice is the parents'.
struct ProviderTerms: Encodable, Equatable {
    enum Advice: String, Encodable {
        /// The terms rule children out, or ask for something a home may not have.
        case against
        /// Allowed with safeguards that the terms describe.
        case withCare
        /// Nobody looked this provider up for Home.
        case unknown
        /// The messages don't leave this Mac.
        case atHome
    }

    let advice: Advice
    let says: String
    let link: String?
    /// The day someone last read the terms for this text. Terms can change without Home noticing.
    let checked: String?

    /// Changes with the text, so a parent who agreed to an earlier one is asked again.
    var fingerprint: String {
        Data(SHA256.hash(data: Data(["child terms 1", advice.rawValue, says, link ?? "", checked ?? ""].joined(separator: "\n").utf8))).token
    }

    static func of(_ provider: Provider) -> ProviderTerms {
        let host = provider.address.host?.lowercased() ?? ""
        func within(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if ProviderRules.isThisMac(provider.address) {
            return ProviderTerms(advice: .atHome, says: "This model runs on this Mac, so questions stay here. It may have fewer safeguards of its own than the large services.",
                                 link: nil, checked: nil)
        }
        if within("googleapis.com") {
            return ProviderTerms(advice: .against, says: "Google’s terms for the Gemini API don’t allow apps that people under 18 are likely to use. If a child uses it here, Google could close the account.",
                                 link: "https://ai.google.dev/gemini-api/terms", checked: "2026-12-24")
        }
        if within("nvidia.com") {
            return ProviderTerms(advice: .against, says: "NVIDIA’s trial service is for testing only, and its terms ask you not to send personal information. Children often write about themselves.",
                                 link: "https://assets.ngc.nvidia.com/products/api-catalog/legal/NVIDIA%20API%20Trial%20Terms%20of%20Service.pdf", checked: "2026-12-24")
        }
        if within("openai.com") {
            return ProviderTerms(advice: .against, says: "OpenAI asks that no personal data of children under 13 is sent unless zero data retention is set up on the account, which OpenAI has to approve. For older children it asks for filters and monitoring.",
                                 link: "https://developers.openai.com/api/docs/guides/safety-checks/under-18-api-guidance", checked: "2026-12-24")
        }
        if within("anthropic.com") {
            return ProviderTerms(advice: .withCare, says: "Anthropic allows services for minors that add their own safeguards, say that it is an AI and follow child privacy law. It doesn’t say how this applies to one family’s home.",
                                 link: "https://support.claude.com/en/articles/9307344-responsible-use-of-anthropic-s-models-guidelines-for-organizations-serving-minors", checked: "2026-12-24")
        }
        return ProviderTerms(advice: .unknown, says: "Home doesn’t know what this provider’s terms say about children. Read them first. Many don’t allow use by children.",
                             link: nil, checked: nil)
    }
}

/// A parent's yes to the note about one provider. It counts for every child in this home, because the provider's
/// account is the home's.
struct TermsConfirmation: Codable, Equatable {
    let fingerprint: String
    let by: String
    let at: Date
}

extension ProviderRules {
    /// Models that look things up on the web by themselves. Only their names give them away.
    static func searchesWeb(_ id: String) -> Bool {
        let words = id.lowercased().split { !$0.isLetter && !$0.isNumber }
        return words.contains { ["search", "sonar", "online", "browsing"].contains($0) } || id.lowercased().contains("deep-research")
    }
}

extension HomeStore {
    static func termsName(_ provider: UUID) -> String { "childTerms/" + provider.uuidString }

    /// Call it inside `locked`. Nil when nobody confirmed the note as it is now.
    private func savedConfirmation(of provider: Provider) throws -> TermsConfirmation? {
        let saved = try saved(TermsConfirmation.self, Self.termsName(provider.id))
        return saved?.fingerprint == ProviderTerms.of(provider).fingerprint ? saved : nil
    }

    func confirmation(of provider: Provider) throws -> TermsConfirmation? {
        try db.locked { try savedConfirmation(of: provider) }
    }

    /// Call it inside `locked`.
    private func savedProvider(_ id: UUID) throws -> Provider {
        guard let provider = try savedProviders().first(where: { $0.id == id }) else { throw HomeError.missing("This provider has been removed.") }
        return provider
    }

    func confirmTerms(of id: UUID, fingerprint: String, by parent: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                let provider = try savedProvider(id), parent = try active(parent)
                guard parent.role.managesHome else { throw HomeError.notAllowed }
                guard fingerprint == ProviderTerms.of(provider).fingerprint else { throw HomeError.busy("The note about this provider has changed. Read it again first.") }
                guard try savedConfirmation(of: provider) == nil else { return }
                try save(TermsConfirmation(fingerprint: fingerprint, by: parent.name, at: now), Self.termsName(id))
                try note(.childProviderOn, by: parent, provider.name)
            }
        }
    }

    /// Children can't use the provider from now on. Which models they had stays, for if a parent confirms again.
    func withdrawTerms(of id: UUID, by parent: UUID) throws {
        try db.locked {
            try db.transaction {
                let provider = try savedProvider(id), parent = try active(parent)
                guard parent.role.managesHome else { throw HomeError.notAllowed }
                guard try saved(TermsConfirmation.self, Self.termsName(id)) != nil else { return }
                try forgetTerms(of: id)
                try note(.childProviderOff, by: parent, provider.name)
            }
        }
    }

    /// Call it inside `locked`.
    func forgetTerms(of provider: UUID) throws {
        try db.execute("DELETE FROM setting WHERE name = ?", [.text(Self.termsName(provider))])
    }

    /// Whether children's rules let this person use a model now. Always true for adults.
    func mayUse(_ choice: ModelChoice, _ person: Account) throws -> Bool {
        guard person.role == .child else { return true }
        return try db.locked { try childMayUse(choice, person.id) }
    }

    /// Call it inside `locked`.
    private func childMayUse(_ choice: ModelChoice, _ child: UUID) throws -> Bool {
        let rules = try savedRules(of: child)
        guard rules.models.contains(choice), rules.internet || !ProviderRules.searchesWeb(choice.model),
              let provider = try savedProviders().first(where: { $0.id == choice.provider }), try savedConfirmation(of: provider) != nil else { return false }
        return try savedModels(of: provider.id).contains { $0.id == choice.model && $0.enabled }
    }

    /// Asked in the step that books a message, so nothing gets around it: not a scheduled question, not another way of
    /// asking, and not a change that a parent makes meanwhile. Call it inside `locked`.
    /// `booked` is for a second look at a question that was booked already.
    func checkChild(_ person: UUID, _ choice: ModelChoice, scheduled: Bool = false, booked: Bool = false, now: Date) throws {
        let account = try active(person)
        guard account.role == .child else { return }
        guard try savedIsOn(.children) else { throw HomeError.childrenOff }
        guard !scheduled else { throw HomeError.childChat }
        guard try childMayUse(choice, person) else { throw HomeError.childModel }
        try checkTime(of: person, try savedRules(of: person), booked: booked, now: now)
    }

    /// Whether a parent can pick a model for a child now. Call it inside `locked`.
    func checkOffered(_ choice: ModelChoice) throws {
        let provider = try savedProvider(choice.provider)
        guard try savedConfirmation(of: provider) != nil else { throw HomeError.busy("Read and confirm the note about \(provider.name) first.") }
        guard try savedModels(of: provider.id).contains(where: { $0.id == choice.model && $0.enabled }) else {
            throw HomeError.missing("This model is turned off or was removed. Turn it on in Providers and models first.")
        }
    }
}
