import Foundation

/// Slows down password guessing. Each wrong attempt after the fourth doubles the wait, up to 15 minutes.
/// A name is forgotten a day after its last attempt.
actor SignInGuard {
    private struct Entry {
        var count = 0
        var last = Date.distantPast
        var until = Date.distantPast
    }

    private static let limit = 1000
    private var failures: [String: Entry] = [:]

    /// Counts the attempt before the password is checked, so parallel guesses are counted too.
    func begin(_ name: String, now: Date = Date()) throws {
        // The same spelling rules as the account lookup, so no variant of a name gets its own count.
        let name = HomeStore.lookup(name)
        var entry = failures[name] ?? Entry()
        guard entry.until <= now else { throw HomeError.wait(Int(entry.until.timeIntervalSince(now).rounded(.up))) }
        if entry.last < now.addingTimeInterval(-86_400) { entry.count = 0 }
        entry.count += 1
        entry.last = now
        entry.until = now.addingTimeInterval(entry.count < 5 ? 0 : min(900, 15 * pow(2, Double(min(entry.count, 20) - 5))))
        if failures[name] == nil, failures.count >= Self.limit { makeRoom(now) }
        failures[name] = entry
    }

    /// Drops names with the fewest attempts first, so made-up names can't push out one that is being guessed.
    private func makeRoom(_ now: Date) {
        failures = failures.filter { $0.value.last >= now.addingTimeInterval(-86_400) }
        guard failures.count >= Self.limit else { return }
        let ordered = failures.sorted { ($0.value.count, $0.value.last) < ($1.value.count, $1.value.last) }
        for (name, _) in ordered.prefix(Self.limit / 10) { failures[name] = nil }
    }

    func succeeded(_ name: String) { failures[HomeStore.lookup(name)] = nil }
}
