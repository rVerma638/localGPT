import Foundation

/// When a task runs, in the time zone it was made in, and what happens to a run whose time passed while Home was off.
/// Digests keep `ScheduleTiming`, which localGPT.app shares.
struct Recurrence: Codable, Equatable {
    enum Rule: Codable, Equatable {
        case once(at: Date)
        case daily(hour: Int, minute: Int)
        /// Sunday is 1. `every` is 2 for every second week. `phase` says which weeks those are.
        case weekly(days: [Int], every: Int, phase: Int, hour: Int, minute: Int)
        /// In a shorter month, a day it doesn't have is its last day.
        case monthly(day: Int, hour: Int, minute: Int)
    }

    /// A run is never made up for more than once, however many were missed.
    enum Missed: String, Codable {
        /// It has to run on time. Two minutes allow for a busy Mac.
        case skip
        case withinHour
        /// The latest one runs as soon as Home is back.
        case latest

        var grace: TimeInterval {
            switch self {
            case .skip: return 120
            case .withinHour: return HomeStore.grace
            case .latest: return .infinity
            }
        }
    }

    /// What there is to do now.
    enum Standing: Equatable {
        case due(Date)
        /// The latest slot is too long ago to run. `count` stops at `countLimit`.
        case missed(Date, count: Int)
        case waiting(Date)
        /// A single run that is behind us.
        case over
    }

    static let weeksRange = 1...8
    static let countLimit = 100

    let rule: Rule
    let zoneID: String
    let missed: Missed

    var repeats: Bool {
        if case .once = rule { return false }
        return true
    }

    private var calendar: Calendar? {
        guard let zone = TimeZone(identifier: zoneID) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// The day's only slot. Building on days, rather than hours, keeps it to one when clocks change: a time that is
    /// skipped becomes the next one there is, and of a time that comes twice only the first counts.
    private func slot(on day: Date, _ calendar: Calendar) -> Date? {
        let hour: Int, minute: Int
        let found = calendar.dateComponents([.weekday, .day], from: day)
        switch rule {
        case .once: return nil
        case .daily(let h, let m): (hour, minute) = (h, m)
        case .weekly(let days, let every, let phase, let h, let m):
            guard let weekday = found.weekday, days.contains(weekday), Self.week(of: day, calendar) % every == phase else { return nil }
            (hour, minute) = (h, m)
        case .monthly(let wanted, let h, let m):
            guard let last = calendar.range(of: .day, in: .month, for: day)?.count, found.day == min(wanted, last) else { return nil }
            (hour, minute) = (h, m)
        }
        return calendar.nextDate(after: calendar.startOfDay(for: day).addingTimeInterval(-1), matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }

    /// Weeks from Monday to Sunday, numbered so that following ones differ by one.
    static func week(of day: Date, _ calendar: Calendar) -> Int {
        let number = calendar.ordinality(of: .day, in: .era, for: day) ?? 0
        return (number - (calendar.component(.weekday, from: day) + 5) % 7) / 7
    }

    /// Far enough for every rule: eight weeks and a whole one, or two months.
    private static let reach = 70

    func next(after date: Date) -> Date? {
        if case .once(let at) = rule { return at > date ? at : nil }
        guard let calendar else { return nil }
        let today = calendar.startOfDay(for: date)
        return (0...Self.reach).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            .compactMap { slot(on: $0, calendar) }.first { $0 > date }
    }

    func latest(upTo date: Date) -> Date? {
        if case .once(let at) = rule { return at <= date ? at : nil }
        guard let calendar else { return nil }
        let today = calendar.startOfDay(for: date)
        return (0...Self.reach).lazy.compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
            .compactMap { slot(on: $0, calendar) }.first { $0 <= date }
    }

    /// `first` is the first slot after it was started, and `processed` the last one that ran or was missed.
    func standing(first: Date, processed: Date?, now: Date) -> Standing {
        func isOpen(_ slot: Date) -> Bool { slot >= first && processed.map { slot > $0 } != false }
        if let slot = latest(upTo: now), isOpen(slot) {
            if now.timeIntervalSince(slot) <= missed.grace { return .due(slot) }
            var count = 1, earlier = slot
            while count < Self.countLimit, repeats, let before = latest(upTo: earlier.addingTimeInterval(-1)), isOpen(before) { (count, earlier) = (count + 1, before) }
            return .missed(slot, count: count)
        }
        let from = [now, first.addingTimeInterval(-1), processed].compactMap { $0 }.max() ?? now
        return next(after: from).map { .waiting($0) } ?? .over
    }

    /// The next runs, for someone to check before they save.
    func preview(after date: Date, count: Int = 5) -> [Date] {
        var dates: [Date] = []
        while dates.count < count, let next = next(after: dates.last ?? date) { dates.append(next) }
        return dates
    }
}

/// How a page writes a recurrence. Dates are sent as seconds, which every browser writes the same way.
struct RecurrenceForm: Codable {
    enum Frequency: String, Codable { case once, daily, weekly, monthly }

    let frequency: Frequency
    var at: Double?
    var weekdays: [Int]?
    /// Every so many weeks. One when it is missing.
    var weeks: Int?
    var day: Int?
    var hour: Int?
    var minute: Int?
    let zone: String
    /// Within an hour when it is missing, as for digests.
    var missed: Recurrence.Missed?

    init(_ timing: Recurrence) {
        (zone, missed) = (timing.zoneID, timing.missed)
        switch timing.rule {
        case .once(let date): (frequency, at) = (.once, date.timeIntervalSince1970)
        case .daily(let hour, let minute): (frequency, self.hour, self.minute) = (.daily, hour, minute)
        case .weekly(let days, let every, _, let hour, let minute): (frequency, weekdays, weeks, self.hour, self.minute) = (.weekly, days, every, hour, minute)
        case .monthly(let day, let hour, let minute): (frequency, self.day, self.hour, self.minute) = (.monthly, day, hour, minute)
        }
    }

    func timing(now: Date) throws -> Recurrence {
        let problem = HomeError.invalid("Choose when the task should run.")
        guard TimeZone(identifier: zone) != nil else { throw problem }
        func made(_ rule: Recurrence.Rule) -> Recurrence { Recurrence(rule: rule, zoneID: zone, missed: missed ?? .withinHour) }
        if frequency == .once {
            guard let at, at.isFinite, at > now.timeIntervalSince1970, at - now.timeIntervalSince1970 < 5 * 366 * 86_400 else { throw problem }
            return made(.once(at: Date(timeIntervalSince1970: at.rounded())))
        }
        guard let hour, let minute, (0...23).contains(hour), (0...59).contains(minute) else { throw problem }
        switch frequency {
        case .monthly:
            guard let day, (1...31).contains(day) else { throw problem }
            return made(.monthly(day: day, hour: hour, minute: minute))
        case .weekly:
            let days = Set(weekdays ?? []).sorted(), every = weeks ?? 1
            guard !days.isEmpty, days.allSatisfy((1...7).contains), Recurrence.weeksRange.contains(every) else { throw problem }
            // Every second week starts with the week of the next run there would be.
            let weekly = made(.weekly(days: days, every: 1, phase: 0, hour: hour, minute: minute))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone) ?? .current
            guard let first = weekly.next(after: now) else { throw problem }
            return made(.weekly(days: days, every: every, phase: Recurrence.week(of: first, calendar) % every, hour: hour, minute: minute))
        default: return made(.daily(hour: hour, minute: minute))
        }
    }
}
