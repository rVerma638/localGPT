import ChatCore
import Foundation

/// The most a task may use in a calendar month. Its person's own monthly limit applies as well, whichever is reached first.
struct TaskBudget: Codable, Equatable {
    struct Money: Codable, Equatable {
        let currency: String
        /// As it was typed, so nothing is rounded.
        let amount: String
    }

    static let tokensRange = 1...1_000_000_000

    /// Always there, because tokens can be counted even when nobody entered a price.
    let tokens: Int
    /// Needs a price in the same currency. Without one the cost is unknown, and the task doesn't run.
    let money: Money?

    static func checked(tokens: Int, currency: String?, amount: String?) throws -> TaskBudget {
        guard tokensRange.contains(tokens) else { throw HomeError.invalid("Enter how many tokens this task may use in a month.") }
        guard currency != nil || amount != nil else { return TaskBudget(tokens: tokens, money: nil) }
        guard let currency, let amount else { throw HomeError.invalid("Enter an amount and its currency, or neither.") }
        let checked = try Rate.currency(currency)
        guard let amount = Rate.number(amount) else { throw HomeError.invalid("Enter the most to spend in a month as a number with a point, such as 2.50.") }
        return TaskBudget(tokens: tokens, money: Money(currency: checked, amount: amount))
    }

    /// The longest reply that fits, up to `output`. Nil when it would be too short to be an answer.
    /// `used` includes everything that unfinished replies could still have used.
    func room(for input: Int, output: Int, after used: Usage, at rate: Rate?) throws -> Int? {
        var room = min(output, tokens - used.total - input)
        if let money {
            guard let rate, rate.currency == money.currency else { throw HomeError.unknownTaskCost }
            let left = Rate.decimal(money.amount) - Cost.amounts(used, at: rate).atMost - Rate.cost(input, at: rate.input)
            guard left >= 0 else { return nil }
            let price = Rate.decimal(rate.output)
            if Rate.cost(output, at: rate.output) > left {
                var exact = left * 1_000_000 / price, whole = Decimal()
                NSDecimalRound(&whole, &exact, 0, .down)
                room = min(room, NSDecimalNumber(decimal: whole).intValue)
            }
        }
        return room >= max(1, min(output, HomeStore.shortestReply)) ? room : nil
    }
}

extension HomeStore {
    /// Call it inside `locked`.
    func used(byTask task: UUID, of person: UUID, now: Date) throws -> Usage {
        try db.rows("""
        SELECT count(*), coalesce(sum(input), 0), coalesce(sum(output), 0), coalesce(sum(max(held - output, 0)), 0)
        FROM usage WHERE account_id = ? AND task_id = ? AND at >= ?
        """, [.text(person.uuidString), .text(task.uuidString), .int(Int(Self.month(of: now).timeIntervalSince1970))]) {
            Usage(messages: $0.int(0), input: $0.int(1), output: $0.int(2), held: $0.int(3))
        }.first ?? Usage()
    }

    /// Call it inside `locked`.
    func savedRate(of choice: ModelChoice) throws -> Rate? {
        try db.rows("SELECT currency, input, output, source FROM rate WHERE provider_id = ? AND model = ?",
                    [.text(choice.provider.uuidString), .text(choice.model)]) { Self.rate($0, from: 0) }.first
    }

    /// What a task used this month, and its estimated cost where there is a price.
    func spending(of task: PromptTask, person: UUID, now: Date = Date()) throws -> (used: Usage, rate: Rate?) {
        try db.locked { (try used(byTask: task.id, of: person, now: now), try savedRate(of: task.choice)) }
    }
}
