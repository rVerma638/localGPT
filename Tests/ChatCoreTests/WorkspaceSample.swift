import ChatCore
import Foundation

struct WorkspaceSample {
    let name = "Studio move"
    let summary = "Permits, suppliers, and the move-in checklist."
    let notes: [KnowledgeSource]
    let clock: Date
    let lastRun: Date
    let timing: ScheduleTiming

    static let studio: WorkspaceSample = {
        // The sample has a fixed clock so it tells the same story on every Mac.
        let zone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let clock = Date(timeIntervalSince1970: 1_779_120_000)
        let lastRun = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: clock) ?? clock
        let fixtures = [
            ("Permits.md", """
            # Access and permits

            - [ ] Renew the loading-zone permit by Friday.
            - [ ] Confirm the delivery window with building management.
            - [x] Register the move with reception.
            """),
            ("Move-in.md", """
            # Move-in checklist

            - [x] Order packing crates.
            - [ ] Send the final floor plan to the movers.
            """)
        ]
        let notes = fixtures.compactMap { title, text in
            try? KnowledgeSource(kind: .note, title: title, bytes: Data(text.utf8))
        }
        return WorkspaceSample(notes: notes, clock: clock, lastRun: lastRun,
            timing: .weekly(weekday: 2, hour: 8, minute: 0, zoneID: zone.identifier))
    }()

    var scope: Set<UUID> { Set(notes.map(\.id)) }
    var matches: [KnowledgeMatch] { DigestContent.citations(from: notes, scope: scope) }
    var nextRun: Date? { timing.next(after: clock) }

    func dateLabel(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: timing.zoneID)
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    func citationLabel(_ match: KnowledgeMatch) -> String {
        let name = notes.first { $0.id == match.sourceID }?.title ?? "Source"
        return "\(name) · Line \(match.line)"
    }
}
