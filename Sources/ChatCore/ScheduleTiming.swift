import Foundation

public enum ScheduleTiming: Codable, Equatable, Sendable {
    case once(at: Date, zoneID: String)
    case daily(hour: Int, minute: Int, zoneID: String)
    case weekly(weekday: Int, hour: Int, minute: Int, zoneID: String)

    public var zoneID: String {
        switch self {
        case .once(_, let zone), .daily(_, _, let zone), .weekly(_, _, _, let zone): return zone
        }
    }

    public var repeats: Bool {
        if case .once = self { return false }
        return true
    }

    public func next(after date: Date) -> Date? {
        guard let zone = TimeZone(identifier: zoneID) else { return nil }
        let components: DateComponents
        switch self {
        case .once(let at, _):
            return at > date ? at : nil
        case .daily(let hour, let minute, _):
            components = DateComponents(hour: hour, minute: minute, second: 0)
        case .weekly(let day, let hour, let minute, _):
            guard (1...7).contains(day) else { return nil }
            components = DateComponents(hour: hour, minute: minute, second: 0, weekday: day)
        }
        guard let hour = components.hour, (0...23).contains(hour),
              let minute = components.minute, (0...59).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func slot(after date: Date) -> Date? {
            calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }
        guard let found = slot(after: date) else { return nil }
        // When clocks go back an hour repeats, and some versions of Foundation return its second pass
        // once the first is over. Only the first pass is a slot.
        let earlier = slot(after: calendar.startOfDay(for: found).addingTimeInterval(-1))
        return earlier.map { $0 < found } == true ? slot(after: found) : found
    }

    /// Use the same cursor for the next-run display and worker. Older missed
    /// occurrences are skipped. An unprocessed eligible occurrence may be due now.
    public func pending(first: Date, after processed: Date?, now: Date, grace: TimeInterval) -> Date? {
        let earliest = now.addingTimeInterval(-grace)
        if processed == nil, first >= earliest { return first }
        guard repeats else { return nil }
        // Calendar's boundary is exclusive. Include a slot exactly at the cutoff.
        let cutoff = Date(timeIntervalSinceReferenceDate: earliest.timeIntervalSinceReferenceDate.nextDown)
        return next(after: max(processed ?? first, cutoff))
    }
}
