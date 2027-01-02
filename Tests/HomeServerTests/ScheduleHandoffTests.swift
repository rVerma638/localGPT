import ChatCore
import CryptoKit
import Foundation
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// Two made-up stores, one of localGPT.app and one of Home, with a clock that the tests move.
final class ScheduleHandoffTests: HomeTestCase {
    private let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var source: DesktopSource { DesktopSource(folder: app, key: DesktopSample.key) }
    private struct CutOff: Error {}

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: app)
        try super.tearDownWithError()
    }

    /// Follows the rules of the app's `DigestTicket` and `DigestRequest`. `DesktopReaderAppTests` checks the handoff against the real ones.
    /// Unlike the real one, it can be started again after it died, which makes the test stricter.
    private final class Worker {
        let place: URL, timing: ScheduleTiming, first: Date
        private var lock: Int32 = -1
        private(set) var slots: [Date] = []

        init(_ place: URL, _ timing: ScheduleTiming, first: Date) { (self.place, self.timing, self.first) = (place, timing, first) }
        deinit { die() }

        private func path(_ name: String) -> String { place.appendingPathComponent(name).path }

        func start() {
            guard lock < 0, !FileManager.default.fileExists(atPath: path("stopped")) else { return }
            lock = open(path("worker"), O_RDWR)
            XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        }

        func die() {
            if lock >= 0 { close(lock) }
            lock = -1
        }

        func look(at now: Date) {
            guard lock >= 0 else { return }
            while let due = timing.pending(first: first, after: slots.max(), now: now, grace: 3600), due <= now {
                let control = open(path("control"), O_RDWR)
                defer { close(control) }
                XCTAssertEqual(flock(control, LOCK_EX), 0)
                guard !FileManager.default.fileExists(atPath: path("stopped")) else { return die() }
                let name = String(due.timeIntervalSinceReferenceDate.bitPattern, radix: 16) + ".receipt"
                XCTAssertTrue(FileManager.default.createFile(atPath: path(name), contents: Data("only its name matters here".utf8)))
                slots.append(due)
            }
        }
    }

    /// The sample's schedule, daily at 7:30, as if it had been made just now.
    private func sample() throws -> Worker {
        try DesktopSample.write(to: app)
        let digests = app.appendingPathComponent("Digests"), id = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: digests.path).first)
        let place = digests.appendingPathComponent(id)
        for name in try FileManager.default.contentsOfDirectory(atPath: place.path) { try FileManager.default.removeItem(at: place.appendingPathComponent(name)) }
        for name in ["control", "worker"] { try Data().write(to: place.appendingPathComponent(name)) }
        return Worker(place, .daily(hour: 7, minute: 30, zoneID: "UTC"), first: Date(timeIntervalSince1970: 1_767_268_800))
    }

    private func home() throws -> (HomeStore, Account, UUID) {
        let store = try HomeStore(folder: folder, key: key)
        let sam = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery"))
        _ = try store.migrate(source, MigrationChoice(), for: sam)
        return (store, sam, try XCTUnwrap(try store.schedules(of: sam.id).first?.id))
    }

    /// Both sides look every ten minutes. The handoff happens on the fourth day, is cut off at `step`, and is asked for again an hour
    /// later. Both sides start again after the cut.
    func testEachSlotRunsOnceWhereverItIsCutOff() throws {
        for moment in [7.0, 7.5, 7.6, 20] {
            for step in [nil] + HomeStore.HandoffStep.allCases.map(Optional.some) {
                try? FileManager.default.removeItem(at: folder)
                try? FileManager.default.removeItem(at: app)
                let worker = try sample()
                var (store, sam, id) = try home()
                worker.start()
                // The first slot is at noon, as in the sample, and midnight comes before it.
                let midnight = worker.first.addingTimeInterval(-12 * 3600), cut = midnight.addingTimeInterval((3 * 24 + moment) * 3600)
                for tick in 0..<(8 * 144) {
                    let now = midnight.addingTimeInterval(Double(tick) * 600)
                    if now >= cut, now < cut.addingTimeInterval(600) {
                        if let step {
                            XCTAssertThrowsError(try store.takeOver(id, from: source, for: sam.id, now: now) { if $0 == step { throw CutOff() } }) { XCTAssertTrue($0 is CutOff) }
                            store = try HomeStore(folder: folder, key: key)
                            worker.die()
                            worker.start()
                        } else { try store.takeOver(id, from: source, for: sam.id, now: now) }
                    }
                    if now >= cut.addingTimeInterval(3000), now < cut.addingTimeInterval(3600) { try store.takeOver(id, from: source, for: sam.id, now: now) }
                    // Either can be first.
                    if tick % 2 == 0 { worker.look(at: now) }
                    try store.runDue(now: now)
                    if tick % 2 == 1 { worker.look(at: now) }
                }
                let homes = try store.runs(of: sam.id).map(\.due), all = (worker.slots + homes).sorted()
                let expected = [worker.first] + (1..<8).map { midnight.addingTimeInterval((Double($0) * 24 + 7.5) * 3600) }
                XCTAssertEqual(all, expected, "at \(moment), cut off at \(String(describing: step))")
                XCTAssertFalse(homes.isEmpty || worker.slots.isEmpty)
            }
        }
    }

    func testWhatCannotBeKnownStaysPaused() throws {
        let worker = try sample(), (store, sam, id) = try home()
        func state() throws -> DigestSchedule.State? { try store.schedules(of: sam.id).first?.state }
        func refused(_ why: String) throws {
            XCTAssertThrowsError(try store.takeOver(id, from: source, for: sam.id), why) { XCTAssertTrue(($0 as? HomeError)?.localizedDescription.contains("stays paused") == true, "\($0)") }
            XCTAssertEqual(try state(), .paused, why)
            XCTAssertThrowsError(try store.setSchedule(id, active: true, of: sam.id), why)
        }
        // Not running here, as in a copy of the folder or after a restart of the Mac.
        try refused("no worker")
        XCTAssertFalse(FileManager.default.fileExists(atPath: worker.place.appendingPathComponent("stopped").path), "and the app's side is as it was")
        for name in ["control", "worker"] {
            let file = worker.place.appendingPathComponent(name)
            try FileManager.default.removeItem(at: file)
            try refused("no " + name)
            try Data().write(to: file)
        }
        // Another key or folder.
        XCTAssertThrowsError(try store.takeOver(id, from: DesktopSource(folder: app, key: Data(repeating: 9, count: 32)), for: sam.id)) { XCTAssertTrue($0 is DesktopReadError) }
        XCTAssertEqual(try state(), .paused)
        // Whoever stops it in the app settles it.
        try Data().write(to: worker.place.appendingPathComponent("stopped"))
        try store.takeOver(id, from: source, for: sam.id)
        XCTAssertEqual(try state(), .active)
        // From here on it is an ordinary schedule of Home, also after another import.
        try store.setSchedule(id, active: false, of: sam.id)
        try store.takeOver(id, from: source, for: sam.id)
        _ = try store.migrate(source, MigrationChoice(), for: sam)
        XCTAssertEqual(try state(), .stopped)
        try store.setSchedule(id, active: true, of: sam.id)
        XCTAssertEqual(try state(), .active)
    }

    func testABusyAppIsAskedAgainLater() throws {
        let worker = try sample(), (store, sam, id) = try home()
        worker.start()
        let control = open(worker.place.appendingPathComponent("control").path, O_RDWR)
        XCTAssertEqual(flock(control, LOCK_EX), 0)
        XCTAssertThrowsError(try store.takeOver(id, from: source, for: sam.id)) { XCTAssertTrue(($0 as? HomeError)?.localizedDescription.contains("right now") == true) }
        close(control)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worker.place.appendingPathComponent("stopped").path))
        try store.takeOver(id, from: source, for: sam.id)
        XCTAssertEqual(try store.schedules(of: sam.id).first?.state, .active)
    }

    func testThePageSeesWhatWaitsAndOnlyTheOwnerSettlesIt() async throws {
        let worker = try sample()
        worker.start()
        let server = try HomeServer(folder: folder, key: key, desktop: DesktopAccess(folder: app) { DesktopSample.key })
        try await server.application().test(.router) { client in
            let owner = Browser(client), alex = Browser(client)
            try await self.setUp(owner, server)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await self.openDesktop(owner)
            try await owner.call(.post, "/api/migration/import", [:])
            func schedule() async throws -> [String: Any] {
                let view = try await owner.object(.get, "/api/digests")
                return try XCTUnwrap((view["schedules"] as? [[String: Any]])?.first)
            }
            let before = try await schedule(), id = try XCTUnwrap(before["id"] as? String)
            XCTAssertEqual(before["awaitsHandoff"] as? Bool, true)
            XCTAssertEqual(before["state"] as? String, "paused")
            try await alex.call(.post, "/api/migration/schedules/\(id)", [:], expect: 403)
            try await owner.call(.post, "/api/migration/schedules/\(UUID())", [:], expect: 404)
            for _ in 0..<2 { try await owner.call(.post, "/api/migration/schedules/\(id)", [:]) }
            let after = try await schedule()
            XCTAssertEqual(after["awaitsHandoff"] as? Bool, false)
            XCTAssertEqual(after["state"] as? String, "active")
        }
    }
}
