import XCTest
import ChatCore
@testable import Desktop

final class BackgroundJobTests: XCTestCase {
    private func ticket(now: Date = Date()) throws -> JobTicket {
        let job = JobTicket(chatID: UUID(), messageID: UUID(), isolated: true, now: now)
        try job.prepare()
        addTeardownBlock { job.cleanUp() }
        return job
    }

    func testOnlyOneClaimAndOneDispatch() throws {
        let job = try ticket()
        try job.claim()
        XCTAssertThrowsError(try job.claim())
        try job.admit()
        XCTAssertThrowsError(try job.admit())
    }

    func testStopWinsEvenAfterDesktopRemovesReceipt() throws {
        let job = try ticket()
        try job.claim()
        try job.publish(.stopped)
        try job.publish(.answer("Late"))
        XCTAssertEqual(try job.read(), .stopped)
        XCTAssertThrowsError(try job.admit())
        let delayed = try ticket()
        try delayed.claim()
        try delayed.publish(.stopped)
        delayed.cleanUp()
        XCTAssertThrowsError(try delayed.admit())
        XCTAssertThrowsError(try delayed.publish(.answer("Late")))
    }

    func testReceiptCannotBeSubstitutedOrOverwritten() throws {
        let job = try ticket()
        let other = try ticket()
        let answer = "Synthetic receipt marker"
        try job.publish(.answer(answer))
        try job.publish(.stopped)
        XCTAssertEqual(try job.read(), .answer(answer))
        let bytes = try Data(contentsOf: job.directory.appendingPathComponent("receipt"))
        XCTAssertNil(bytes.range(of: Data(answer.utf8)))
        try bytes.write(to: other.directory.appendingPathComponent("receipt"))
        XCTAssertThrowsError(try other.read())
    }

    func testExpiredRequestNeverStarts() async throws {
        let job = try ticket(now: Date(timeIntervalSince1970: 0))
        await WorkerRequest(ticket: job, mode: .demo, model: "", messages: [],
                            credential: nil).execute()
        XCTAssertEqual(try job.read(), .expired)
    }
}
