import Foundation

/// Starting values for an age, so parents don't set everything by hand. A preset is only a way to fill in the rules:
/// each value can be changed afterwards, and nothing remembers the preset but its name.
enum ChildPreset: String, Codable, CaseIterable {
    case little, young, older, teen, almostAdult

    static func forAge(_ age: Int) -> ChildPreset {
        switch age {
        case ..<7: return .little
        case 7...9: return .young
        case 10...12: return .older
        case 13...15: return .teen
        default: return .almostAdult
        }
    }

    var ages: String {
        switch self {
        case .little: return "Up to 6"
        case .young: return "7 to 9"
        case .older: return "10 to 12"
        case .teen: return "13 to 15"
        case .almostAdult: return "16 and older"
        }
    }

    var values: Values {
        func values(_ from: Int, _ to: Int, _ messages: Int?, _ minutes: Int?, _ voice: ChildVoice, open: [ChildTopic] = [], parent: [ChildTopic]) -> Values {
            Values(window: .init(from: from * 60, to: to * 60), daily: ChildDaily(messages: messages, minutes: minutes), voice: voice,
                   topics: Dictionary(uniqueKeysWithValues: ChildTopic.allCases.map { ($0.rawValue, open.contains($0) ? .open : parent.contains($0) ? .parent : .careful) }))
        }
        switch self {
        case .little: return values(7, 19, 20, 30, .simple, parent: ChildTopic.allCases)
        // The same as a child whose age nobody entered.
        case .young: return values(7, 20, 30, 60, .simple, parent: [.adult, .body, .drugs, .hate, .risky, .contact])
        case .older: return values(7, 21, 60, 90, .older, parent: [.adult, .risky, .contact])
        case .teen: return values(6, 22, 100, 120, .teen, open: [.body, .upsetting], parent: [.adult])
        case .almostAdult: return values(6, 23, nil, nil, .teen, open: [.body, .upsetting, .violence], parent: [])
        }
    }

    struct Values: Encodable, Equatable {
        /// The same every day.
        let window: ChildHours.Window
        let daily: ChildDaily
        let voice: ChildVoice
        let topics: [String: TopicLevel]
    }
}

extension ChildRules {
    /// Models, internet, alerts, help, deleting chats and a pause are left alone. No age settles those.
    mutating func apply(_ preset: ChildPreset) {
        let values = preset.values
        hours.days = Array(repeating: values.window, count: 7)
        (daily, voice, topics, self.preset, keptFrom) = (values.daily, values.voice, values.topics, preset, nil)
    }

    /// Whether the values a preset fills in are still those that every child starts with.
    private var isUntouched: Bool {
        let standard = ChildRules()
        return preset == nil && hours == standard.hours && daily == standard.daily && voice == standard.voice && topics == standard.topics
    }

    /// Entering the birthday picks the starting preset. Once a parent has changed anything, it is only suggested.
    mutating func setBorn(_ born: Birthday?, now: Date) {
        self.born = born
        if let born, isUntouched { apply(.forAge(born.age(on: now))) }
    }

    /// The preset for the age now, when another one is in use and no parent has turned it down.
    func suggestion(now: Date) -> ChildPreset? {
        guard let born else { return nil }
        let fitting = ChildPreset.forAge(born.age(on: now))
        return fitting == preset || fitting == keptFrom ? nil : fitting
    }
}
