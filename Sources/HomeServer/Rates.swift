import ChatCore
import Foundation
import Hummingbird

/// What a model costs, as an admin read it somewhere. Providers' lists don't say, so nothing is assumed.
struct Rate: Codable, Equatable {
    /// Three letters, such as USD. Amounts in different currencies are never added up.
    let currency: String
    /// Prices per million tokens, kept as they were typed so nothing is rounded.
    let input: String
    let output: String
    /// Where the prices came from, such as a web address.
    let source: String

    /// Zero is a real price, such as for a model on this Mac. A missing one is an error, not zero.
    static func checked(currency: String, input: String, output: String, source: String) throws -> Rate {
        let currency = try self.currency(currency)
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...300).contains(source.count), !source.contains(where: \.isNewline) else {
            throw HomeError.invalid("Say where the price comes from, in up to 300 characters.")
        }
        guard !ProviderRules.looksLikeKey(source) else { throw HomeError.invalid("That looks like an API key. Enter where the price comes from.") }
        return Rate(currency: currency, input: try price(input), output: try price(output), source: source)
    }

    static func currency(_ text: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard text.utf8.count == 3, text.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw HomeError.invalid("Enter the currency’s three letters, such as USD.")
        }
        return text
    }

    private static func price(_ text: String) throws -> String {
        guard let price = number(text) else {
            throw HomeError.invalid("Enter each price per million tokens as a number with a point, such as 0.15.")
        }
        return price
    }

    /// Nil unless it is a plain amount of money, zero or more.
    static func number(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), (1...6).contains(parts[0].count), parts.count == 1 || (1...6).contains(parts[1].count),
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return text
    }

    static func decimal(_ number: String) -> Decimal { Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")) ?? 0 }

    /// The price of one kind of token.
    static func cost(_ tokens: Int, at price: String) -> Decimal { Decimal(tokens) * decimal(price) / 1_000_000 }
}

/// An estimate from tokens and typed-in prices. The provider's bill is what counts.
struct Cost: Encodable, Equatable {
    let currency: String
    /// Decimal numbers as text, because a browser would round them.
    let amount: String
    /// With the longest that unfinished replies could have been. The same as `amount` when there are none.
    let atMost: String

    init(_ usage: Usage, at rate: Rate) {
        let found = Self.amounts(usage, at: rate)
        self.init(currency: rate.currency, amount: found.amount, atMost: found.atMost)
    }

    init(currency: String, amount: Decimal, atMost: Decimal) {
        (self.currency, self.amount, self.atMost) = (currency, "\(amount)", "\(atMost)")
    }

    /// One total for each currency, in the order of their letters.
    static func totals(_ models: [ModelUsage]) -> [Cost] {
        var sums: [String: (amount: Decimal, atMost: Decimal)] = [:]
        for model in models {
            guard let rate = model.rate else { continue }
            let cost = amounts(model.usage, at: rate), sum = sums[rate.currency] ?? (0, 0)
            sums[rate.currency] = (sum.amount + cost.amount, sum.atMost + cost.atMost)
        }
        return sums.sorted { $0.key < $1.key }.map { Cost(currency: $0.key, amount: $0.value.amount, atMost: $0.value.atMost) }
    }

    static func amounts(_ usage: Usage, at rate: Rate) -> (amount: Decimal, atMost: Decimal) {
        let amount = Rate.cost(usage.input, at: rate.input) + Rate.cost(usage.output, at: rate.output)
        return (amount, amount + Rate.cost(usage.held, at: rate.output))
    }
}

/// A price as the admins see it.
struct SavedRate: Encodable, Equatable {
    let provider: UUID
    let model: String
    let rate: Rate
    /// When an admin last entered it.
    let entered: Date
}

extension HomeStore {
    /// Call it inside `locked`.
    static func rate(_ row: CipherDatabase.Row, from column: Int32) -> Rate {
        Rate(currency: row.text(column), input: row.text(column + 1), output: row.text(column + 2), source: row.text(column + 3))
    }

    func rates() throws -> [SavedRate] {
        try db.locked {
            try db.rows("SELECT provider_id, model, entered, currency, input, output, source FROM rate ORDER BY provider_id, model") {
                SavedRate(provider: try $0.uuid(0), model: $0.text(1), rate: Self.rate($0, from: 3), entered: Date(timeIntervalSince1970: TimeInterval($0.int(2))))
            }
        }
    }

    /// Nil takes the price away. A removed provider keeps its prices, so the month it left in still adds up.
    func setRate(_ rate: Rate?, for model: String, of provider: Provider, by actor: Account, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                let place: [CipherDatabase.Value] = [.text(provider.id.uuidString), .text(model)]
                if let rate {
                    try db.execute("INSERT OR REPLACE INTO rate(provider_id, model, entered, currency, input, output, source) VALUES (?, ?, ?, ?, ?, ?, ?)",
                                   place + [.int(Int(now.timeIntervalSince1970)), .text(rate.currency), .text(rate.input), .text(rate.output), .text(rate.source)])
                } else {
                    try db.execute("DELETE FROM rate WHERE provider_id = ? AND model = ?", place)
                    guard db.changes == 1 else { return }
                }
                try note(rate == nil ? .rateRemoved : .rateChanged, by: actor, model, provider.name)
            }
        }
    }
}

extension HomeServer {
    func addRates(to router: Router<BasicRequestContext>) {
        router.get("/api/admin/rates") { request, _ in
            _ = try self.admin(request)
            return try Self.json(try self.store.rates())
        }

        struct Form: Decodable {
            struct Prices: Decodable {
                let currency: String
                let input: String
                let output: String
                let source: String
            }
            let model: String
            /// Missing to take the price away.
            let rate: Prices?
        }
        router.put("/api/admin/providers/:id/rates") { request, context in
            let form = try await self.adminForm(Form.self, request)
            let actor = try self.admin(request)
            let provider = try self.store.provider(try Self.id(context))
            guard ProviderRules.validModel(form.model) else { throw HomeError.invalid("Enter the model’s exact ID.") }
            let rate = try form.rate.map { try Rate.checked(currency: $0.currency, input: $0.input, output: $0.output, source: $0.source) }
            try self.store.setRate(rate, for: form.model, of: provider, by: actor)
            return try Self.json(try self.store.rates())
        }
    }
}
