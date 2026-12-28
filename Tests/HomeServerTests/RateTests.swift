import Foundation
import XCTest
@testable import HomeServer

/// Estimated costs from made-up prices. No real provider's price is used.
final class RateTests: HomeTestCase {
    private let provider = Provider(id: UUID(), name: "Fake", kind: .openAI, address: URL(string: "https://example.com/v1")!, key: secret)
    private let price = Rate(currency: "USD", input: "0.15", output: "0.6", source: "made-up price list")

    private func home() throws -> (store: HomeStore, owner: Account) {
        let store = try HomeStore(folder: folder, key: key)
        try store.add(provider)
        return (store, try store.createOwner(name: "Sam", password: PasswordHash("correct horse battery")))
    }

    private func use(_ store: HomeStore, _ person: UUID, model: String = "small", _ counts: TokenUsage, _ ending: ReplyBill.Ending = .complete,
                     booked: Int = 1_000_000, now: Date = Date()) throws {
        let booking = try store.reserve(for: person, provider: provider, model: model, bytes: 30, output: booked, now: now)
        try store.settle(booking.entry, .served(counts, bytes: 3, ending))
    }

    func testAKnownTotalToTheLastDigit() throws {
        let (store, owner) = try home()
        for _ in 0..<3 { try use(store, owner.id, TokenUsage(input: 1_234_567, output: 89_123)) }
        var found = try store.usage(of: owner.id)
        XCTAssertNil(found.models.first?.cost, "tokens are reported without a price")
        XCTAssertEqual(found.used, Usage(messages: 3, input: 3_703_701, output: 267_369))
        try store.setRate(price, for: "small", of: provider, by: owner)
        found = try store.usage(of: owner.id)
        // 3.703701 × 0.15 + 0.267369 × 0.6
        XCTAssertEqual(found.models.first?.cost, Cost(currency: "USD", amount: Decimal(string: "0.71597655")!, atMost: Decimal(string: "0.71597655")!))
        XCTAssertEqual(found.models.first?.cost?.amount, "0.71597655")
        XCTAssertEqual(found.used, Usage(messages: 3, input: 3_703_701, output: 267_369), "a price changes no tokens")
        XCTAssertEqual(found.models.first?.rate, price)
    }

    func testMissingPricesAreNotFreeAndCurrenciesStayApart() throws {
        let (store, owner) = try home()
        for model in ["small", "large", "local", "unknown"] { try use(store, owner.id, model: model, TokenUsage(input: 1_000_000, output: 1_000_000)) }
        try store.setRate(price, for: "small", of: provider, by: owner)
        try store.setRate(Rate(currency: "EUR", input: "1", output: "2", source: "made up"), for: "large", of: provider, by: owner)
        try store.setRate(Rate(currency: "USD", input: "0", output: "0", source: "runs on this Mac"), for: "local", of: provider, by: owner)
        let models = try store.usage(of: owner.id).models
        XCTAssertEqual(Cost.totals(models).map { [$0.currency, $0.amount] }, [["EUR", "3"], ["USD", "0.75"]])
        XCTAssertEqual(models.first { $0.model == "local" }?.cost?.amount, "0")
        XCTAssertNil(models.first { $0.model == "unknown" }?.cost)
        // Taking a price away brings back plain tokens.
        try store.setRate(nil, for: "small", of: provider, by: owner)
        XCTAssertNil(try store.usage(of: owner.id).models.first { $0.model == "small" }?.cost)
        XCTAssertEqual(try store.rates().map(\.model), ["large", "local"])
    }

    func testAnUnfinishedReplyGivesARange() throws {
        let (store, owner) = try home()
        try store.setRate(Rate(currency: "USD", input: "1", output: "10", source: "made up"), for: "small", of: provider, by: owner)
        // It broke off after 100,000 of up to 500,000 tokens.
        try use(store, owner.id, TokenUsage(input: 200_000, output: 100_000), .brokenOff, booked: 500_000)
        let cost = try XCTUnwrap(try store.usage(of: owner.id).models.first?.cost)
        XCTAssertEqual([cost.amount, cost.atMost], ["1.2", "5.2"])
        // One that was never served costs nothing.
        let refused = try store.reserve(for: owner.id, provider: provider, model: "small", bytes: 30, output: 500_000)
        try store.settle(refused.entry, .notServed)
        XCTAssertEqual(try store.usage(of: owner.id).models.first?.cost, cost)
    }

    func testAMonthHoldsOnlyItsOwnMessages() throws {
        let (store, owner) = try home()
        try store.setRate(Rate(currency: "USD", input: "1", output: "1", source: "made up"), for: "small", of: provider, by: owner)
        let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: HomeStore.month(of: Date())))
        try use(store, owner.id, TokenUsage(input: 1_000_000, output: 1_000_000), now: next.addingTimeInterval(-1))
        XCTAssertEqual(try store.usage(of: owner.id, now: next.addingTimeInterval(-1)).models.first?.cost?.amount, "2")
        XCTAssertTrue(try store.usage(of: owner.id, now: next).models.isEmpty)
        try use(store, owner.id, TokenUsage(input: 3_000_000, output: 1_000_000), now: next)
        XCTAssertEqual(try store.usage(of: owner.id, now: next).models.first?.cost?.amount, "4")
    }

    func testAPriceFollowsTheProviderAndNotItsName() throws {
        let (store, owner) = try home()
        try store.setRate(price, for: "small", of: provider, by: owner)
        try use(store, owner.id, TokenUsage(input: 1_000_000, output: 1_000_000))
        let renamed = Provider(id: provider.id, name: "Renamed", kind: provider.kind, address: provider.address, key: provider.key)
        try store.replace(provider, with: renamed)
        // Another provider takes the old name.
        let other = Provider(id: UUID(), name: "Fake", kind: .compatible, address: provider.address, key: "another-synthetic-key")
        try store.add(other)
        let entry = try store.reserve(for: owner.id, provider: other, model: "small", bytes: 30, output: 10).entry
        try store.settle(entry, .served(TokenUsage(input: 5, output: 5), bytes: 3, .complete))
        var models = try store.usage(of: owner.id).models
        XCTAssertEqual(models.map { $0.cost?.amount }, ["0.75", nil])
        // The month still adds up after the provider is removed.
        try store.deleteProvider(provider.id)
        models = try store.usage(of: owner.id).models
        XCTAssertEqual(models.map { $0.cost?.amount }, ["0.75", nil])
    }

    func testEarlierUsageFindsItsProviderUnlessTwoShareTheName() throws {
        let owner: Account
        do {
            let (store, found) = try home()
            owner = found
            for name in ["Twin", "Twin"] {
                try store.add(Provider(id: UUID(), name: name, kind: .compatible, address: provider.address, key: "made-up-key"))
            }
            try store.db.locked {
                try store.db.execute("DROP INDEX usage_task; ALTER TABLE usage DROP COLUMN task_id; ALTER TABLE usage DROP COLUMN provider_id; DROP TABLE rate; DROP TABLE project_chat; DROP TABLE project_member; DROP TABLE project; DROP TABLE approval; DROP TABLE task_run; DROP TABLE task; PRAGMA user_version = 8")
                for name in ["Fake", "Twin", "Gone"] {
                    try store.db.execute("INSERT INTO usage(account_id, at, provider, model, input, output) VALUES (?, ?, ?, 'small', 1000000, 0)",
                                         [.text(owner.id.uuidString), .int(Int(Date().timeIntervalSince1970)), .text(name)])
                }
            }
        }
        let store = try HomeStore(folder: folder, key: key)
        for provider in try store.providers() { try store.setRate(price, for: "small", of: provider, by: owner) }
        let models = try store.usage(of: owner.id).models
        XCTAssertEqual(models.count, 3)
        for model in models { XCTAssertEqual(model.cost?.amount, model.provider == "Fake" ? "0.15" : nil) }
    }

    func testPricesAreCheckedAndOnlyForAdmins() async throws {
        try await withHome { owner, _, fake, id in
            let path = "/api/admin/providers/\(id)/rates"
            func form(_ change: [String: String] = [:]) -> [String: Any] {
                ["model": "small", "rate": ["currency": "usd", "input": "0.15", "output": "0.60", "source": "made-up price list"].merging(change) { $1 }]
            }
            for wrong in [["input": ""], ["input": "-1"], ["input": "1e3"], ["output": "0,15"], ["output": "."], ["input": "1.1234567"], ["input": "NaN"],
                          ["currency": "$"], ["currency": "EURO"], ["source": " "], ["source": "sk-made-up"]] {
                try await owner.call(.put, path, form(wrong), expect: 400)
            }
            let empty = try await owner.call(.get, "/api/admin/rates") as? [Any]
            XCTAssertEqual(empty?.count, 0)
            let saved = try await owner.call(.put, path, form()) as? [[String: Any]]
            XCTAssertEqual((saved?.first?["rate"] as? [String: Any])?["currency"] as? String, "USD")
            XCTAssertNotNil(saved?.first?["entered"] as? String)

            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await kim.call(.put, path, form(), expect: 403)
            try await kim.call(.get, "/api/admin/rates", expect: 403)
            do {
                let chat = try await kim.object(.post, "/api/messages", ["provider": id, "model": "small", "text": "A private question"])
                _ = try await kim.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            }
            owner.received = ""
            let view = try await owner.object(.get, "/api/admin/usage")
            let people = try XCTUnwrap(view["people"] as? [[String: Any]])
            let hers = try XCTUnwrap(people.first { $0["name"] as? String == "Kim" })
            // 11 tokens in and 2 out.
            XCTAssertEqual((hers["costs"] as? [[String: String]]), [["currency": "USD", "amount": "0.00000285", "atMost": "0.00000285"]])
            XCTAssertEqual(hers["unpriced"] as? Int, 0)
            try await owner.call(.put, path, ["model": "small"])
            let after = try await owner.object(.get, "/api/admin/usage")
            let later = try XCTUnwrap((after["people"] as? [[String: Any]])?.first { $0["name"] as? String == "Kim" })
            XCTAssertEqual((later["costs"] as? [Any])?.count, 0)
            XCTAssertEqual(later["unpriced"] as? Int, 1)
            let events = try await owner.call(.get, "/api/admin/activity") as? [[String: Any]]
            XCTAssertEqual(events?.prefix(1).compactMap { $0["kind"] as? String }, ["rateRemoved"])
            for text in ["A private question", "Hello there", secret] { XCTAssertFalse(owner.received.contains(text), text) }
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1, "a price asks the provider nothing")
        }
    }
}
