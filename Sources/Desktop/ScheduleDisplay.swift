import Foundation
import ChatCore

func formatted(_ date: Date, zoneID: String) -> String {
    let f = DateFormatter()
    f.timeZone = TimeZone(identifier: zoneID)
    f.dateStyle = .medium
    f.timeStyle = .medium
    return f.string(from: date) + " · " + zoneID
}

func scheduleDescription(_ timing: ScheduleTiming) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timing.zoneID) ?? .current
    switch timing {
    case .once: return "Once"
    case .daily(let hour, let minute, _):
        return "Daily at " + localTime(hour, minute)
    case .weekly(let weekday, let hour, let minute, _):
        let symbol = calendar.weekdaySymbols.indices.contains(weekday - 1) ? calendar.weekdaySymbols[weekday - 1] : "Weekly"
        return "Weekly on \(symbol) at " + localTime(hour, minute)
    }
}

private func localTime(_ hour: Int, _ minute: Int) -> String {
    String(format: "%02d:%02d", hour, minute)
}
