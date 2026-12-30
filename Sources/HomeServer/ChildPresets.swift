import Foundation

/// A preset is only a way to fill in the rules: each value can be changed afterwards, and nothing remembers the preset
/// but its name.
extension ChildRules {
    /// Models, internet, alerts, help, deleting chats and a pause are left alone. No age settles those.
    mutating func fill(from preset: ChildPreset) {
        let values = preset.values
        hours.days = Array(repeating: values.window, count: 7)
        (daily, voice, topics, self.preset, keptFrom) = (values.daily, values.voice, values.topics, preset.name, nil)
    }

    /// Entering the birthday picks the starting preset. Once a parent has changed anything, it is only suggested.
    mutating func setBorn(_ born: Birthday?, now: Date, _ guide: ChildGuide) {
        let standard = guide.startingRules
        let untouched = preset == nil && hours == standard.hours && daily == standard.daily && voice == standard.voice && topics == standard.topics
        self.born = born
        if let born, untouched, let fitting = guide.preset(forAge: born.age(on: now)) { fill(from: fitting) }
    }

    /// The preset for the age now, when another one is in use and no parent has turned it down.
    func suggestion(now: Date, _ guide: ChildGuide) -> String? {
        guard let born, let fitting = guide.preset(forAge: born.age(on: now))?.name else { return nil }
        return fitting == preset || fitting == keptFrom ? nil : fitting
    }
}
