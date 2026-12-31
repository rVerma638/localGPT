import Foundation

/// When a child was born, as far as a parent wants to say. It stays in this home's encrypted file and is never put into
/// anything that is sent to a provider.
struct Birthday: Codable, Equatable {
    let year: Int
    var month: Int?
    var day: Int?

    /// The youngest the child can be on that day. A year alone counts as its last day, so nobody is taken for older.
    func age(on date: Date, in calendar: Calendar = .gregorian) -> Int {
        let today = calendar.dateComponents([.year, .month, .day], from: date)
        let month = self.month ?? 12, day = self.day ?? 31
        let had = (today.month ?? 1, today.day ?? 1) >= (month, day)
            || (self.day == nil && isLastDay(today, of: month, calendar))
        return max(0, (today.year ?? year) - year - (had ? 0 : 1))
    }

    /// Without a day, the birthday counts as the end of its month, which not every month has on the 31st.
    private func isLastDay(_ today: DateComponents, of month: Int, _ calendar: Calendar) -> Bool {
        guard today.month == month, let first = calendar.date(from: DateComponents(year: today.year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first) else { return false }
        return today.day == days.count
    }

    /// Whether it is a real day that isn't ahead and lies within the last 20 years.
    func isPossible(on date: Date, in calendar: Calendar = .gregorian) -> Bool {
        guard month != nil || day == nil else { return false }
        let first = DateComponents(year: year, month: month ?? 1, day: day ?? 1)
        guard first.isValidDate(in: calendar), let start = calendar.date(from: first) else { return false }
        return start <= date && year >= calendar.component(.year, from: date) - 20
    }
}

extension Calendar {
    /// Birthdays are written in this calendar, whichever one the Mac shows.
    static var gregorian: Calendar { Calendar(identifier: .gregorian) }
}

/// What one child's account may do. Each child starts with these defaults, and a parent can change every one of them.
/// A parent here is the owner or an admin, the same people who manage the account.
struct ChildRules: Codable, Equatable {
    var born: Birthday?
    /// Whether the child can delete their own chats. A parent may want to look back on them.
    var deletesChats = false
    /// The only models the child can ask, each picked by a parent. Their provider needs a parent's yes as well.
    var models: [ModelChoice] = []
    /// Whether models that search the web by themselves may be used. Home gives no model a web search of its own, and
    /// one that it gets later has to ask this first.
    var internet = false
    var hours = ChildHours.every(.init(from: 7 * 60, to: 20 * 60))
    var daily = ChildDaily(messages: 30, minutes: 60)
    /// Holds everything until a parent takes it back.
    var paused = false
    /// What to do with a question about each `ChildTopic`, by its short name. One that isn't here counts as the guide says.
    var topics: [String: TopicLevel] = [:]
    var voice = ChildVoice.simple
    /// Whether parents are told when the child seems to need help.
    var alerts = true
    /// The one that filled in the values last. They may have been changed since.
    var preset: String?
    /// A suggested one that a parent turned down, so it isn't suggested again.
    var keptFrom: String?
    var help = ChildHelp()

    init() {}

    /// Rules that were saved before a setting existed get its default.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self), standard = ChildRules()
        born = try saved.decodeIfPresent(Birthday.self, forKey: .born)
        deletesChats = try saved.decodeIfPresent(Bool.self, forKey: .deletesChats) ?? standard.deletesChats
        models = try saved.decodeIfPresent([ModelChoice].self, forKey: .models) ?? standard.models
        internet = try saved.decodeIfPresent(Bool.self, forKey: .internet) ?? standard.internet
        hours = try saved.decodeIfPresent(ChildHours.self, forKey: .hours) ?? standard.hours
        daily = try saved.decodeIfPresent(ChildDaily.self, forKey: .daily) ?? standard.daily
        paused = try saved.decodeIfPresent(Bool.self, forKey: .paused) ?? standard.paused
        topics = try saved.decodeIfPresent([String: TopicLevel].self, forKey: .topics) ?? standard.topics
        voice = try saved.decodeIfPresent(ChildVoice.self, forKey: .voice) ?? standard.voice
        alerts = try saved.decodeIfPresent(Bool.self, forKey: .alerts) ?? standard.alerts
        preset = try saved.decodeIfPresent(String.self, forKey: .preset)
        keptFrom = try saved.decodeIfPresent(String.self, forKey: .keptFrom)
        help = try saved.decodeIfPresent(ChildHelp.self, forKey: .help) ?? standard.help
    }
}

extension HomeStore {
    static func rulesName(_ child: UUID) -> String { "child/" + child.uuidString }

    /// Call it inside `locked`.
    func savedRules(of child: UUID) throws -> ChildRules {
        try saved(ChildRules.self, Self.rulesName(child)) ?? guide.startingRules
    }

    /// Nil for someone who isn't a child, whom no such rules hold back.
    func rules(for person: Account) throws -> ChildRules? {
        guard person.role == .child else { return nil }
        try refreshGuide()
        return try db.locked { try savedRules(of: person.id) }
    }

    /// The child whose rules an owner or admin asked for.
    func child(_ id: UUID, for parent: UUID) throws -> (account: Account, rules: ChildRules) {
        try refreshGuide()
        return try db.locked { try managedChild(id, by: parent) }
    }

    /// Call it inside `locked`.
    func managedChild(_ id: UUID, by parent: UUID) throws -> (account: Account, rules: ChildRules) {
        let person = try managed(id, by: parent).0
        guard person.role == .child else { throw HomeError.invalid("These rules are for child accounts only.") }
        return (person, try savedRules(of: id))
    }

    /// The change counts from the child's next request, because the rules are read anew each time.
    func changeRules(of id: UUID, by parent: UUID, _ change: (inout ChildRules) throws -> Void) throws {
        try refreshGuide()
        try db.locked {
            try db.transaction {
                let (child, old) = try managedChild(id, by: parent)
                var new = old
                try change(&new)
                guard new != old else { return }
                try save(new, Self.rulesName(id))
                try note(.childRulesChanged, by: try active(parent), child.name)
            }
        }
    }
}
