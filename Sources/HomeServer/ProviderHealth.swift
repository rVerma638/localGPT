import ChatCore
import Foundation

/// What a request showed about a provider, its key or one of its models.
enum ProviderSign: Sendable {
    /// It sent its list of models. Many providers do that without checking the key.
    case listed
    /// A model answered, so the provider, the key and the model all work.
    case replied
    /// A model used up its length before it wrote anything. The provider and key work, but the model proved nothing.
    case ranOut
    case failed(ProviderFailure)
    /// A plain test message failed, so the length of a chat can't be the reason.
    case testFailed(ProviderFailure)

    var trial: ProviderModel.Trial? {
        switch self {
        case .listed, .ranOut: return nil
        case .replied: return .answered
        case .failed(.model), .testFailed(.model): return .notFound
        // A chat's refusal can be about what it asked, so only a test decides.
        case .testFailed(.denied): return .notFound
        // A plain rejection isn't enough. Some providers send it for a spending limit too.
        case .testFailed(.unsupported), .testFailed(.tooLong), .testFailed(.format): return .incompatible
        case .failed, .testFailed: return nil
        }
    }

    /// Problems that concern the whole provider. One model's trouble says nothing about the others.
    var problem: ProviderHealth.Problem? {
        guard case .failed(let failure) = self else {
            if case .testFailed(let failure) = self { return ProviderSign.failed(failure).problem }
            return nil
        }
        switch failure {
        case .key: return .key
        case .billing: return .billing
        case .limit: return .limit
        case .unavailable: return .unavailable
        case .connection: return .connection
        default: return nil
        }
    }
}

/// How a provider did when it was last used. It is never checked in the background, so nothing is sent just for this.
struct ProviderHealth: Codable, Equatable {
    enum Problem: String, Codable {
        case key, billing, limit, unavailable, connection
    }

    /// When it last answered anything.
    var connected: Date?
    /// When a model last ran, which is what proves the key. Forgotten when the provider turns the key down.
    var replied: Date?
    /// Set by a failure and cleared by the next success that shows it is over.
    var problem: Problem?
    var failed: Date?

    mutating func note(_ sign: ProviderSign, now: Date) {
        switch sign {
        case .replied, .ranOut:
            (connected, replied, problem, failed) = (now, now, nil, nil)
        case .listed:
            connected = now
            // A list shows that the provider can be reached. Many send it whatever the key or the credit, so only a
            // reply clears the other problems.
            if problem == .connection || problem == .unavailable { (problem, failed) = (nil, nil) }
        case .failed, .testFailed:
            guard let new = sign.problem else { return }
            if new == .key { replied = nil }
            // Trouble that passes by itself doesn't hide one that someone has to solve.
            if problem == .key || problem == .billing, new != .key, new != .billing { return }
            (problem, failed) = (new, now)
        }
    }

    /// OpenAI and Anthropic check the key before they send their list.
    func provesKey(of kind: Provider.Kind) -> Bool {
        problem != .key && (replied != nil || (kind != .compatible && connected != nil))
    }
}

/// Whether a model can be chosen, and what is known about it. Being listed by a provider only makes it `unknown`.
enum ModelStanding: String, Encodable {
    /// It answered here.
    case working
    /// It hasn't been tried with this key.
    case unknown
    /// The provider didn't offer it to this account when it was last used.
    case unavailable
    /// A test showed that it can't take or give a plain message.
    case unsupported
    /// An admin turned it off, or never turned it on.
    case off
    /// It isn't in the provider's models any more, or the provider was removed.
    case removed

    init(_ model: ProviderModel?) {
        guard let model else { self = .removed; return }
        guard model.enabled else { self = .off; return }
        switch model.trial {
        case .untried: self = .unknown
        case .answered: self = .working
        case .notFound: self = .unavailable
        case .incompatible: self = .unsupported
        }
    }
}

struct ModelChoice: Codable, Equatable {
    let provider: UUID
    let model: String
}

/// Both are kept as settings, so an earlier build of the app can still open the file and ignores them.
extension HomeStore {
    private static func healthName(_ provider: UUID) -> String { "provider/" + provider.uuidString }
    private static func preferenceName(_ person: UUID) -> String { "model/" + person.uuidString }

    /// Call it inside `locked`.
    private func saved<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        try setting(name).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    /// Call it inside `locked`.
    private func save(_ value: some Encodable, _ name: String) throws {
        try set(name, to: String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    }

    func health(of provider: UUID) throws -> ProviderHealth {
        try db.locked { try saved(ProviderHealth.self, Self.healthName(provider)) } ?? ProviderHealth()
    }

    /// Call it inside `locked`.
    func forgetHealth(of provider: UUID) throws {
        try db.execute("DELETE FROM setting WHERE name = ?", [.text(Self.healthName(provider))])
    }

    /// Ignored when the provider was removed or its key replaced since the request was sent.
    func record(_ sign: ProviderSign, for model: String? = nil, of provider: Provider, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                guard try !db.rows("SELECT 1 FROM provider WHERE id = ? AND secret = ?",
                                   [.text(provider.id.uuidString), .text(provider.key)], read: { _ in true }).isEmpty else { return }
                if let model, let trial = sign.trial { try mark(trial, for: model, of: provider) }
                var health = try saved(ProviderHealth.self, Self.healthName(provider.id)) ?? ProviderHealth()
                health.note(sign, now: now)
                try save(health, Self.healthName(provider.id))
            }
        }
    }

    func preferredModel(of person: UUID) throws -> ModelChoice? {
        try db.locked { try saved(ModelChoice.self, Self.preferenceName(person)) }
    }

    func setPreferredModel(_ choice: ModelChoice, of person: UUID) throws {
        try db.locked { try save(choice, Self.preferenceName(person)) }
    }
}
