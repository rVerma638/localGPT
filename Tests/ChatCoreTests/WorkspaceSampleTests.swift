import XCTest
@testable import Desktop

final class WorkspaceSampleTests: XCTestCase {
    func testSampleUsesRealDigestCitationsAndWeeklyTiming() throws {
        let sample = WorkspaceSample.studio
        XCTAssertEqual(sample.notes.map(\.title), ["Permits.md", "Move-in.md"])
        XCTAssertEqual(sample.matches.map(\.line), [3, 4, 4])
        let excerpts = sample.matches.compactMap { $0.resolve(in: sample.notes, scope: sample.scope) }
        XCTAssertEqual(excerpts, [
            "- [ ] Renew the loading-zone permit by Friday.",
            "- [ ] Confirm the delivery window with building management.",
            "- [ ] Send the final floor plan to the movers."
        ])
        XCTAssertEqual(sample.dateLabel(sample.lastRun, format: "yyyy-MM-dd HH:mm"), "2026-05-18 08:00")
        XCTAssertEqual(sample.dateLabel(try XCTUnwrap(sample.nextRun), format: "yyyy-MM-dd HH:mm"), "2026-05-25 08:00")
    }
}
