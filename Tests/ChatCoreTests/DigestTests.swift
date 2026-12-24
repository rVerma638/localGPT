import ChatCore
import Darwin
import XCTest
@testable import Desktop

final class DigestTests: XCTestCase {
    private let monday = ScheduleTiming.weekly(weekday: 2, hour: 8, minute: 0, zoneID: "America/New_York")

    func testWeeklyTimeInPinnedZoneAcrossDaylightSaving() throws {
        let iso = ISO8601DateFormatter()
        let before = try XCTUnwrap(iso.date(from: "2027-03-07T18:00:00Z"))
        let first = try XCTUnwrap(monday.next(after: before))
        XCTAssertEqual(iso.string(from: first), "2027-03-08T13:00:00Z")
        let next = try XCTUnwrap(monday.next(after: first))
        XCTAssertEqual(iso.string(from: next), "2027-03-15T12:00:00Z")

        let spring = ScheduleTiming.weekly(weekday: 1, hour: 2, minute: 30, zoneID: "America/New_York")
        let gap = try XCTUnwrap(iso.date(from: "2027-03-14T00:00:00Z"))
        XCTAssertEqual(try iso.string(from: XCTUnwrap(spring.next(after: gap))), "2027-03-14T07:00:00Z")

        let fall = ScheduleTiming.weekly(weekday: 1, hour: 1, minute: 30, zoneID: "America/New_York")
        let fold = try XCTUnwrap(iso.date(from: "2027-11-07T00:00:00Z"))
        let early = try XCTUnwrap(fall.next(after: fold))
        XCTAssertEqual(iso.string(from: early), "2027-11-07T05:30:00Z")
        XCTAssertEqual(try iso.string(from: XCTUnwrap(fall.next(after: early))), "2027-11-14T06:30:00Z")
    }

    func testOnceAndDailyNextRunAndMissedSlots() throws {
        let iso = ISO8601DateFormatter()
        let first = try XCTUnwrap(iso.date(from: "2027-03-13T13:00:00Z"))
        let once = ScheduleTiming.once(at: first, zoneID: "America/New_York")
        XCTAssertEqual(once.next(after: first.addingTimeInterval(-1)), first)
        XCTAssertNil(once.next(after: first))
        XCTAssertEqual(once.pending(first: first, after: nil, now: first.addingTimeInterval(30), grace: 3600), first)
        XCTAssertNil(once.pending(first: first, after: first, now: first, grace: 3600))
        XCTAssertNil(once.pending(first: first, after: nil, now: first.addingTimeInterval(3601), grace: 3600))

        let daily = ScheduleTiming.daily(hour: 8, minute: 0, zoneID: "America/New_York")
        let next = try XCTUnwrap(daily.next(after: first))
        XCTAssertEqual(iso.string(from: next), "2027-03-14T12:00:00Z")
        let wake = try XCTUnwrap(iso.date(from: "2027-03-16T12:30:00Z"))
        let pending = try XCTUnwrap(daily.pending(first: first, after: nil, now: wake, grace: 3600))
        XCTAssertEqual(iso.string(from: pending), "2027-03-16T12:00:00Z")
        let after = try XCTUnwrap(daily.pending(first: first, after: pending, now: wake, grace: 3600))
        XCTAssertEqual(iso.string(from: after), "2027-03-17T12:00:00Z")

        let autumn = ScheduleTiming.daily(hour: 1, minute: 30, zoneID: "America/New_York")
        let earlier = try XCTUnwrap(iso.date(from: "2027-11-07T05:30:00Z"))
        XCTAssertEqual(try iso.string(from: XCTUnwrap(autumn.next(after: earlier))), "2027-11-08T06:30:00Z")
    }

    func testDigestOnlyCitesOpenTasksInSelectedNotes() throws {
        let note = try KnowledgeSource(kind: .note, title: "Permits.md",
            bytes: Data("# Permits\r\n- [ ] Renew permit\r\n- [x] Order cables\r\nSend notes elsewhere.".utf8))
        let decoy = try KnowledgeSource(kind: .note, title: "Decoy.md",
            bytes: Data("- [ ] Unrelated fixture".utf8))
        let scope: Set<UUID> = [note.id]
        let citations = DigestContent.citations(from: [decoy, note], scope: scope)
        XCTAssertEqual(citations.map(\.sourceID), [note.id])
        XCTAssertEqual(citations.map(\.line), [2])
        XCTAssertEqual(citations.first?.resolve(in: [note], scope: scope), "- [ ] Renew permit")
    }

    func testOneClaimOneReceiptAndStopFencesPublication() throws {
        let due = Date()
        let action = DigestAction(id: UUID(), name: "Test", sourceIDs: [])
        let ticket = DigestTicket(action: action, timing: monday, first: due, isolated: true)
        defer { ticket.cleanUp() }
        try ticket.prepare()
        let worker = try ticket.acquireWorker()
        defer { close(worker) }

        XCTAssertEqual(ticket.status, .running)
        XCTAssertThrowsError(try ticket.acquireWorker())
        let result = DigestReport(due: due, citations: [])
        try ticket.publish(result)
        try ticket.publish(result)
        XCTAssertEqual(try ticket.reports(), [result])
        try ticket.stop()
        XCTAssertEqual(ticket.status, .stopped)
        XCTAssertThrowsError(try ticket.publish(DigestReport(due: due.addingTimeInterval(60), citations: [])))
        XCTAssertEqual(try ticket.reports(), [result])
    }
}
