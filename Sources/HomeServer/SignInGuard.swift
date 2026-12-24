import Foundation

/// Slows down password guessing. Each wrong attempt after the fourth doubles the wait, up to 15 minutes.
actor SignInGuard {
    private var failures: [String: (count: Int, until: Date)] = [:]

    /// Counts the attempt before the password is checked, so parallel guesses are counted too.
    func begin(_ name: String, now: Date = Date()) throws {
        let name = name.lowercased()
        if let entry = failures[name], entry.until > now {
            throw HomeError.wait(Int(entry.until.timeIntervalSince(now).rounded(.up)))
        }
        if failures.count > 1000 { failures = failures.filter { $0.value.until > now } }
        let count = (failures[name]?.count ?? 0) + 1
        let wait = count < 5 ? 0 : min(900, 15 * pow(2, Double(min(count, 20) - 5)))
        failures[name] = (count, now.addingTimeInterval(wait))
    }

    func succeeded(_ name: String) { failures[name.lowercased()] = nil }
}
