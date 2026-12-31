import Foundation

/// When a child may ask, and how much in a day. Times are those of a clock on the wall, so they stay the same when
/// clocks change.
struct ChildHours: Codable, Equatable {
    /// Minutes after midnight. `to` is the first minute that is closed again, and 1440 is the end of the day.
    struct Window: Codable, Equatable {
        let from: Int
        let to: Int

        var isPossible: Bool { from >= 0 && from < to && to <= 1440 }
    }

    /// Sunday first. Nil for a day without any time.
    var days: [Window?]
    /// Nil for the time zone of the Mac.
    var zone: String?

    static func every(_ window: Window) -> ChildHours { ChildHours(days: Array(repeating: window, count: 7), zone: nil) }

    var isPossible: Bool {
        days.count == 7 && days.allSatisfy { $0?.isPossible != false } && zone.map { TimeZone(identifier: $0) != nil } != false
    }

    var calendar: Calendar {
        var calendar = Calendar.gregorian
        calendar.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
        return calendar
    }

    /// The first moment of the day with this time. When clocks go back, a time comes twice, and only the first counts.
    /// One that is skipped becomes the next there is.
    private func moment(_ minute: Int, on day: Date, _ calendar: Calendar) -> Date? {
        if minute == 1440 { return calendar.date(byAdding: .day, value: 1, to: day) }
        return calendar.nextDate(after: day.addingTimeInterval(-1), matching: DateComponents(hour: minute / 60, minute: minute % 60, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }

    /// `day` is the start of a day.
    private func span(on day: Date, _ calendar: Calendar) -> Range<Date>? {
        guard days.count == 7, let window = days[calendar.component(.weekday, from: day) - 1],
              let from = moment(window.from, on: day, calendar), let to = moment(window.to, on: day, calendar), from < to else { return nil }
        return from..<to
    }

    func isOpen(at now: Date) -> Bool {
        let calendar = calendar
        return span(on: calendar.startOfDay(for: now), calendar)?.contains(now) == true
    }

    /// When it opens next. Nil when no day has any time.
    func opens(after now: Date) -> Date? {
        let calendar = calendar, today = calendar.startOfDay(for: now)
        return (0...7).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            .compactMap { span(on: calendar.startOfDay(for: $0), calendar)?.lowerBound }.first { $0 > now }
    }
}

/// The most in one day. Nil means that a parent set no limit.
struct ChildDaily: Codable, Equatable {
    var messages: Int?
    var minutes: Int?

    static let messagesRange = 0...10_000
    static let minutesRange = 0...1440

    var isPossible: Bool {
        messages.map(Self.messagesRange.contains) != false && minutes.map(Self.minutesRange.contains) != false
    }
}

/// What a child used today. Home can't see how long someone reads, so each question counts as five minutes from when
/// it was sent. Questions close together share them.
struct ChildUse: Encodable, Equatable {
    static let perQuestion: TimeInterval = 5 * 60

    let messages: Int
    let minutes: Int

    /// `times` are when the questions were sent, the earliest first.
    init(times: [Date], now: Date) {
        messages = times.count
        var total: TimeInterval = 0, covered = Date.distantPast
        for time in times {
            let end = min(time.addingTimeInterval(Self.perQuestion), now), start = max(time, covered)
            if end > start { total += end.timeIntervalSince(start) }
            covered = max(covered, end)
        }
        minutes = Int(total / 60)
    }
}

/// A child's wish for more time, and what a parent made of it. It is no rule, so it is kept apart from the rules.
struct MoreTime: Codable, Equatable {
    /// Waiting for a parent's answer.
    var asked: Date?
    var declined: Date?
    /// Until then, neither the hours nor the limits for a day hold the child back. A pause does.
    var until: Date?

    static let range = 5...240
    /// How long after a no the child has to wait before asking again.
    static let rest: TimeInterval = 30 * 60
}

/// How things stand for a child at one moment.
struct ChildStanding: Encodable, Equatable {
    enum State: String, Encodable {
        case open, paused
        /// Outside the hours.
        case closed
        /// The day's limit is used up.
        case used
    }

    let state: State
    let used: ChildUse
    /// Nil without a limit.
    let messagesLeft: Int?
    let minutesLeft: Int?
    /// When the hours open next, while they are closed.
    let opens: Date?
    /// Given by a parent and still running.
    let extraUntil: Date?
    let asked: Date?

    init(rules: ChildRules, more: MoreTime, times: [Date], now: Date) {
        used = ChildUse(times: times, now: now)
        messagesLeft = rules.daily.messages.map { max(0, $0 - times.count) }
        minutesLeft = rules.daily.minutes.map { [used] in max(0, $0 - used.minutes) }
        extraUntil = more.until.flatMap { $0 > now ? $0 : nil }
        asked = more.asked
        let isOpen = rules.hours.isOpen(at: now)
        opens = isOpen ? nil : rules.hours.opens(after: now)
        state = rules.paused ? .paused : extraUntil != nil ? .open : !isOpen ? .closed : messagesLeft == 0 || minutesLeft == 0 ? .used : .open
    }
}

extension HomeStore {
    private static func moreName(_ child: UUID) -> String { "childTime/" + child.uuidString }

    /// Call it inside `locked`.
    private func savedMore(of child: UUID) throws -> MoreTime { try saved(MoreTime.self, Self.moreName(child)) ?? MoreTime() }

    /// Call it inside `locked`.
    private func standing(of child: UUID, _ rules: ChildRules, now: Date) throws -> ChildStanding {
        let midnight = rules.hours.calendar.startOfDay(for: now)
        // A question that the provider never took isn't in the ledger, so it doesn't count. Nor does the check that each question gets first.
        let times = try db.rows("SELECT at FROM usage WHERE account_id = ? AND at >= ? AND at <= ? AND task_id != '\(Self.checkMark)' ORDER BY at",
                                [.text(child.uuidString), .int(Int(midnight.timeIntervalSince1970)), .int(Int(now.timeIntervalSince1970))]) {
            Date(timeIntervalSince1970: TimeInterval($0.int(0)))
        }
        return ChildStanding(rules: rules, more: try savedMore(of: child), times: times, now: now)
    }

    func standing(of child: UUID, now: Date = Date()) throws -> ChildStanding {
        try db.locked { try standing(of: child, try savedRules(of: child), now: now) }
    }

    /// Call it inside `locked`. A question that is `booked` is itself part of what was used today, so only the rest is
    /// checked again.
    func checkTime(of child: UUID, _ rules: ChildRules, booked: Bool, now: Date) throws {
        switch try standing(of: child, rules, now: now).state {
        case .open: return
        case .paused: throw HomeError.childPaused
        case .closed: throw HomeError.childHours
        case .used: if !booked { throw HomeError.childDay }
        }
    }

    // MARK: More time

    /// One wish at a time. Asking twice changes nothing.
    func askForMore(_ child: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                guard try active(child).role == .child else { throw HomeError.notAllowed }
                var more = try savedMore(of: child)
                guard more.asked == nil else { return }
                guard more.declined.map({ now.timeIntervalSince($0) >= MoreTime.rest }) != false else { throw HomeError.childAskedLately }
                more.asked = now
                try save(more, Self.moreName(child))
            }
        }
    }

    /// `minutes` from now, also without having been asked. Nil says no, and ends time that was given before.
    func giveMore(_ minutes: Int?, to child: UUID, by parent: UUID, now: Date = Date()) throws {
        try db.locked {
            try db.transaction {
                let person = try managedChild(child, by: parent).account
                var more = try savedMore(of: child)
                if minutes == nil, more.asked != nil { more.declined = now }
                more.asked = nil
                more.until = minutes.map { now.addingTimeInterval(TimeInterval($0) * 60) }
                if minutes != nil { more.declined = nil }
                try save(more, Self.moreName(child))
                if let minutes { try note(.childTimeGiven, by: try active(parent), person.name, String(minutes)) }
            }
        }
    }
}
