import ChatCore
import Foundation
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer

final class DigestTests: HomeTestCase {
    private let noon = Date(timeIntervalSince1970: 1_767_268_800) // 1 January 2026, 12:00 UTC
    private let list = "# Week\n- [x] order cables\n- [ ] renew permit\n- [ ] call the school\n"

    private func at(_ hours: Double) -> Date { noon.addingTimeInterval(hours * 3600) }

    /// A store with one owner, one text and one digest.
    private func start() throws -> (store: HomeStore, person: UUID, file: UUID, digest: UUID) {
        let store = try HomeStore(folder: folder, key: key)
        let person = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery")).id
        let note = try KnowledgeSource(kind: .note, title: "Week.md", bytes: Data(list.utf8))
        try store.library(of: person).add(note)
        try store.addDigest("Week", files: [note.id], for: person)
        return (store, person, note.id, try XCTUnwrap(try store.digests(of: person).first?.id))
    }

    private func daily(_ hour: Int) -> ScheduleTiming { .daily(hour: hour, minute: 0, zoneID: "UTC") }

    func testADailyRunHappensOnceAlsoAcrossRestarts() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.runDue(now: at(0.9))
        XCTAssertEqual(try store.runs(of: person).count, 0)
        for _ in 0..<3 { try store.runDue(now: at(1)) }
        // Another copy of the server, as after a restart.
        let restarted = try HomeStore(folder: folder, key: key)
        try restarted.runDue(now: at(1.1))
        let runs = try restarted.runs(of: person)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].due, at(1))
        XCTAssertEqual(runs[0].citations.map(\.line), [3, 4], "open items only")
        XCTAssertEqual(try restarted.schedules(of: person)[0].next(now: at(1.1)), at(25))
        try restarted.runDue(now: at(25))
        XCTAssertEqual(try restarted.runs(of: person).count, 2)
    }

    func testASavedWebPageGivesItsWords() throws {
        let store = try HomeStore(folder: folder, key: key)
        let person = try store.createOwner(name: "Sam", password: try PasswordHash("correct horse battery")).id
        let page = Data("<html><style>p {}</style><p>- [x] order cables</p>\n\n<p>- [ ] renew &amp; print permit</p></html>".utf8)
        guard case .document(let document) = try FileImport.content(title: "Week.html", bytes: page) else { return XCTFail() }
        let library = try store.library(of: person), file = try library.add(document)
        try store.addDigest("Week", files: [file], for: person)
        try store.runNow(try XCTUnwrap(store.digests(of: person).first).id, for: person)
        XCTAssertEqual(try store.runs(of: person).first?.citations.map(\.line), [2], "the open item, as its line in the words")
        let entry = try XCTUnwrap(library.entries().first)
        XCTAssertEqual(FileImport.text(of: entry, in: page), "- [x] order cables\n- [ ] renew & print permit\n")
    }

    func testTwoServersCannotBothSaveARun() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        let other = try HomeStore(folder: folder, key: key)
        DispatchQueue.concurrentPerform(iterations: 16) { try? ($0 % 2 == 0 ? store : other).runDue(now: at(1)) }
        try store.runDue(now: at(1))
        XCTAssertEqual(try store.runs(of: person).count, 1)
    }

    func testMissedSlotsCauseAtMostOneCatchUp() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.addSchedule(.once(at: at(2), zoneID: "UTC"), for: digest, of: person, now: noon)
        // Three days asleep, awake half an hour after a slot.
        try store.runDue(now: at(73.5))
        try store.runDue(now: at(73.6))
        XCTAssertEqual(try store.runs(of: person).map(\.due), [at(73)])
        XCTAssertEqual(try store.schedules(of: person).map(\.state), [.active, .missed])
        // More than an hour late, the slot is skipped.
        try store.runDue(now: at(99))
        XCTAssertEqual(try store.runs(of: person).count, 1)
        // A clock that goes back doesn't bring a run back.
        try store.runDue(now: at(73.2))
        XCTAssertEqual(try store.runs(of: person).count, 1)
    }

    /// The result and the schedule's place are saved together. When that fails, neither is, and the next round does it once.
    func testAFailedSaveIsDoneOnceLater() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        for (timing, table) in [("BEFORE INSERT", "run"), ("AFTER INSERT", "run"), ("AFTER UPDATE", "schedule")] {
            try store.db.locked { try store.db.execute("CREATE TRIGGER cut_off \(timing) ON \(table) BEGIN SELECT RAISE(FAIL, 'cut off'); END") }
            try store.runDue(now: at(1))
            XCTAssertEqual(try store.runs(of: person).count, 0, "\(timing) \(table)")
            XCTAssertNil(try store.schedules(of: person)[0].processed)
            try store.db.locked { try store.db.execute("DROP TRIGGER cut_off") }
        }
        let restarted = try HomeStore(folder: folder, key: key)
        for _ in 0..<3 { try restarted.runDue(now: at(1.1)) }
        XCTAssertEqual(try restarted.runs(of: person).map(\.due), [at(1)])
    }

    /// Several people and schedules, two copies of the server, and people stopping schedules at the same moment.
    func testManySchedulesUnderPressureRunOnceEach() throws {
        let (store, sam, _, digest) = try start()
        let password = try PasswordHash("a family password")
        let kim = try store.useLink(try store.invite(name: "Kim", role: .member, by: sam).link, password: password).id
        let note = try KnowledgeSource(kind: .note, title: "Kim.md", bytes: Data("- [ ] swim\n".utf8))
        try store.library(of: kim).add(note)
        try store.addDigest("Kim's", files: [note.id], for: kim)
        let other = try store.digests(of: kim)[0].id
        for _ in 0..<5 {
            try store.addSchedule(daily(13), for: digest, of: sam, now: noon)
            try store.addSchedule(.once(at: at(1), zoneID: "UTC"), for: other, of: kim, now: noon)
        }
        let stopped = try store.schedules(of: sam)[0].id
        let second = try HomeStore(folder: folder, key: key)
        DispatchQueue.concurrentPerform(iterations: 12) { round in
            if round == 5 { try? store.setSchedule(stopped, active: false, of: sam, now: at(1)) }
            try? (round % 2 == 0 ? store : second).runDue(now: at(1))
        }
        try store.runDue(now: at(1))
        XCTAssertTrue((4...5).contains(try store.runs(of: sam).count), "the stopped one ran before it was stopped, or not at all")
        XCTAssertEqual(try store.runs(of: kim).count, 5)
        XCTAssertEqual(try store.schedules(of: kim).map(\.state), Array(repeating: .done, count: 5))
        XCTAssertTrue(try store.runs(of: kim).allSatisfy { $0.name == "Kim's" })
    }

    /// Starting a schedule again after the clock went back reaches a slot that already ran.
    func testASlotNeverRunsTwiceAfterTheClockGoesBack() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.runDue(now: at(1))
        let id = try store.schedules(of: person)[0].id
        try store.setSchedule(id, active: false, of: person, now: at(1))
        try store.setSchedule(id, active: true, of: person, now: at(0.5))
        for hour in [1, 1.2, 1.9] { try store.runDue(now: at(hour)) }
        XCTAssertEqual(try store.runs(of: person).map(\.due), [at(1)])
        try store.runDue(now: at(25))
        XCTAssertEqual(try store.runs(of: person).map(\.due), [at(25), at(1)], "the next day is not held up")
    }

    func testNothingRunsWhileAccessIsOff() throws {
        let (store, sam, _, _) = try start()
        let kim = try store.useLink(try store.invite(name: "Kim", role: .member, by: sam).link, password: try PasswordHash("a family password")).id
        let note = try KnowledgeSource(kind: .note, title: "Kim.md", bytes: Data("- [ ] swim\n".utf8))
        try store.library(of: kim).add(note)
        try store.addDigest("Kim's", files: [note.id], for: kim)
        try store.addSchedule(daily(13), for: try store.digests(of: kim)[0].id, of: kim, now: noon)
        try store.setAccess(false, of: kim, by: sam)
        for day in 0..<3 { try store.runDue(now: at(Double(day) * 24 + 1)) }
        XCTAssertEqual(try store.runs(of: kim), [])
        try store.setAccess(true, of: kim, by: sam)
        try store.runDue(now: at(51))
        XCTAssertEqual(try store.runs(of: kim), [], "nothing is made up for")
        try store.runDue(now: at(73))
        XCTAssertEqual(try store.runs(of: kim).map(\.due), [at(73)])
    }

    func testClockChangesRunOnce() throws {
        let (store, person, _, digest) = try start()
        // New York skipped 02:30 on 8 March 2026, and had 01:30 twice on 1 November.
        for (hour, day, month) in [(2, 8, 3), (1, 1, 11)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
            let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            try store.addSchedule(.daily(hour: hour, minute: 30, zoneID: "America/New_York"), for: digest, of: person, now: midnight)
            let before = try store.runs(of: person).count
            for step in 0..<72 { try store.runDue(now: midnight.addingTimeInterval(Double(step) * 300)) }
            XCTAssertEqual(try store.runs(of: person).count, before + 1)
            XCTAssertEqual(try store.runs(of: person).first?.zone, "America/New_York")
            for schedule in try store.schedules(of: person) { try store.deleteSchedule(schedule.id, of: person) }
            XCTAssertNil(try store.runs(of: person).first?.zone, "it goes with the schedule")
        }
    }

    func testStoppingAndLosingAFile() throws {
        let (store, person, file, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        let id = try store.schedules(of: person)[0].id
        try store.setSchedule(id, active: false, of: person, now: noon)
        try store.runDue(now: at(1))
        XCTAssertEqual(try store.runs(of: person).count, 0)
        // Starting again doesn't make up for the time in between.
        try store.setSchedule(id, active: true, of: person, now: at(1.5))
        try store.runDue(now: at(1.6))
        XCTAssertEqual(try store.runs(of: person).count, 0)
        try store.library(of: person).delete(file)
        try store.runDue(now: at(25))
        try store.runDue(now: at(49))
        let runs = try store.runs(of: person)
        XCTAssertEqual(runs.count, 1, "it says so once and stops")
        XCTAssertFalse(runs[0].problem.isEmpty)
        XCTAssertEqual(try store.schedules(of: person)[0].state, .failed)
        XCTAssertThrowsError(try store.setSchedule(id, active: true, of: UUID()))
    }

    // MARK: Changes while a run is reading

    /// Starts a run, holds it after its first text, makes a change from elsewhere and lets it go on.
    private func hold(_ store: HomeStore, now: Date, _ change: @escaping () throws -> Void) throws {
        let reading = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? store.runDue(now: now) {
                reading.signal()
                goOn.wait()
            }
            ended.signal()
        }
        XCTAssertEqual(reading.wait(timeout: .now() + 10), .success, "the run began")
        defer {
            goOn.signal()
            XCTAssertEqual(ended.wait(timeout: .now() + 10), .success)
        }
        try change()
    }

    func testAccessThatEndsWhileARunReadsLeavesNoResult() throws {
        let (store, owner, _, _) = try start()
        let kim = try store.useLink(try store.invite(name: "Kim", role: .member, by: owner).link, password: try PasswordHash("a family password")).id
        let note = try KnowledgeSource(kind: .note, title: "Trip.md", bytes: Data("- [ ] pack\n".utf8))
        try store.library(of: kim).add(note)
        try store.addDigest("Trip", files: [note.id], for: kim)
        let digest = try XCTUnwrap(try store.digests(of: kim).first?.id)
        try store.addSchedule(daily(13), for: digest, of: kim, now: noon)

        try hold(store, now: at(1)) { try store.setAccess(false, of: kim, by: owner) }
        XCTAssertEqual(try store.runs(of: kim), [])
        XCTAssertNil(try store.schedules(of: kim)[0].processed, "the slot isn't used up")
        try store.runDue(now: at(1.1))
        XCTAssertEqual(try store.runs(of: kim), [])
        // Back within the hour, the slot runs once.
        try store.setAccess(true, of: kim, by: owner)
        for hours in [1.2, 1.3] { try store.runDue(now: at(hours)) }
        XCTAssertEqual(try store.runs(of: kim).map(\.due), [at(1)])

        // By hand, too.
        XCTAssertThrowsError(try store.runNow(digest, for: kim, now: at(2)) { try store.setAccess(false, of: kim, by: owner) }) {
            XCTAssertEqual($0 as? HomeError, .signIn)
        }
        XCTAssertEqual(try store.runs(of: kim).count, 1)
        // A role that may not use this counts like no access.
        try store.setAccess(true, of: kim, by: owner)
        try hold(store, now: at(25)) {
            try store.db.locked { try store.db.execute("UPDATE account SET role = 'child' WHERE id = ?", [.text(kim.uuidString)]) }
        }
        XCTAssertEqual(try store.runs(of: kim).count, 1)
    }

    func testAScheduleStoppedRestartedOrRemovedWhileARunReads() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        let id = try store.schedules(of: person)[0].id
        try hold(store, now: at(1)) { try store.setSchedule(id, active: false, of: person, now: self.at(1)) }
        XCTAssertEqual(try store.runs(of: person), [])
        XCTAssertEqual(try store.schedules(of: person)[0].state, .stopped)

        // Stopped and started again: the held run belongs to the earlier start, and the next slot is tomorrow's.
        try store.setSchedule(id, active: true, of: person, now: at(1.5))
        try hold(store, now: at(25)) {
            try store.setSchedule(id, active: false, of: person, now: self.at(25))
            try store.setSchedule(id, active: true, of: person, now: self.at(25.1))
        }
        try store.runDue(now: at(25.2))
        XCTAssertEqual(try store.runs(of: person), [])
        XCTAssertEqual(try store.schedules(of: person)[0].next(now: at(25.2)), at(49))

        try hold(store, now: at(49)) { try store.deleteSchedule(id, of: person) }
        XCTAssertEqual(try store.runs(of: person), [])
    }

    func testADigestOrTextChangedWhileARunReads() throws {
        let (store, person, file, digest) = try start()
        let other = try KnowledgeSource(kind: .note, title: "Trip.md", bytes: Data("- [ ] pack\n".utf8))
        try store.library(of: person).add(other)
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try hold(store, now: at(1)) { try store.changeDigest(digest, name: "Trip", files: [file, other.id], of: person) }
        XCTAssertEqual(try store.runs(of: person), [])
        for hours in [1.1, 1.2] { try store.runDue(now: at(hours)) }
        XCTAssertEqual(try store.runs(of: person).map(\.name), ["Trip"], "the slot runs once, as the digest is now")

        // The first text has been read when it is removed.
        try hold(store, now: at(25)) { try store.library(of: person).delete(file) }
        XCTAssertEqual(try store.runs(of: person).count, 1)
        for hours in [25.1, 25.2] { try store.runDue(now: at(hours)) }
        let runs = try store.runs(of: person)
        XCTAssertEqual(runs.count, 2)
        XCTAssertFalse(runs[0].problem.isEmpty)
        XCTAssertEqual(runs[0].citations, [])
    }

    func testAServerThatStopsWhileReadingLeavesTheSlotToTheNext() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        struct Stopped: Error {}
        try store.runDue(now: at(1)) { throw Stopped() }
        XCTAssertEqual(try store.runs(of: person), [])
        let next = try HomeStore(folder: folder, key: key)
        // The next server runs the slot while the first is still reading.
        try hold(store, now: at(1.1)) { try next.runDue(now: self.at(1.1)) }
        for each in [store, next] { try each.runDue(now: at(1.2)) }
        XCTAssertEqual(try next.runs(of: person).map(\.due), [at(1)])
    }

    func testStartingAgainAfterTheClockWentBackSkipsASlotThatRan() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        let id = try store.schedules(of: person)[0].id
        try store.runDue(now: at(1))
        // Its result is removed, so only the schedule itself remembers the slot.
        try store.deleteRun(try store.runs(of: person)[0].id, of: person)
        try store.setSchedule(id, active: false, of: person, now: at(1.1))
        try store.setSchedule(id, active: true, of: person, now: at(0.5))
        for hours in [0.6, 1, 1.5] { try store.runDue(now: at(hours)) }
        XCTAssertEqual(try store.runs(of: person), [])
        XCTAssertEqual(try store.schedules(of: person)[0].next(now: at(1.5)), at(25))

        // A clock that was a month ahead doesn't stop the schedule for a month.
        try store.runDue(now: at(24 * 30 + 1))
        try store.setSchedule(id, active: false, of: person, now: at(2))
        try store.setSchedule(id, active: true, of: person, now: at(2))
        XCTAssertEqual(try store.schedules(of: person)[0].next(now: at(2)), at(25))
    }

    func testAChangedDigestIsUsedByItsNextRun() throws {
        let (store, person, file, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.runDue(now: at(1))
        let other = try KnowledgeSource(kind: .note, title: "Trip.md", bytes: Data("- [ ] pack\n".utf8))
        try store.library(of: person).add(other)
        XCTAssertThrowsError(try store.changeDigest(digest, name: "Theirs", files: [file], of: UUID()))
        try store.changeDigest(digest, name: "Trip", files: [other.id], of: person)
        // The text it used to cover no longer matters.
        try store.library(of: person).delete(file)
        try store.runDue(now: at(25))
        let runs = try store.runs(of: person)
        XCTAssertEqual(runs.map(\.name), ["Trip", "Week"])
        XCTAssertEqual(runs[0].citations.map(\.sourceID), [other.id])
        XCTAssertEqual(runs[0].problem, "")
        XCTAssertEqual(try store.schedules(of: person)[0].next(now: at(25)), at(49))
    }

    func testEditingADigestRestartsSchedulesThatLostAFile() throws {
        let (store, person, file, digest) = try start()
        let other = try KnowledgeSource(kind: .note, title: "Trip.md", bytes: Data("- [ ] pack\n".utf8))
        try store.library(of: person).add(other)
        try store.addDigest("Other", files: [file], for: person)
        let second = try XCTUnwrap(try store.digests(of: person).last?.id)
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.addSchedule(.once(at: at(1), zoneID: "UTC"), for: digest, of: person, now: noon)
        try store.addSchedule(daily(14), for: digest, of: person, now: noon)
        try store.addSchedule(daily(13), for: second, of: person, now: noon)
        try store.setSchedule(try store.schedules(of: person)[2].id, active: false, of: person, now: noon)
        try store.library(of: person).delete(file)
        try store.runDue(now: at(1))
        XCTAssertEqual(try store.schedules(of: person).map(\.state), [.failed, .failed, .stopped, .failed])

        try store.changeDigest(digest, name: "Trip", files: [other.id], of: person, now: at(2))
        // The single run has passed, the owner stopped the third, and the last belongs to a digest that wasn't edited.
        XCTAssertEqual(try store.schedules(of: person).map(\.state), [.active, .failed, .stopped, .failed])
        XCTAssertEqual(try store.schedules(of: person)[0].next(now: at(2)), at(25), "the slot that failed is not made up for")
        let before = try store.runs(of: person).count
        try store.runDue(now: at(2.1))
        XCTAssertEqual(try store.runs(of: person).count, before)
        try store.runDue(now: at(25))
        let runs = try store.runs(of: person)
        XCTAssertEqual(runs.count, before + 1)
        XCTAssertEqual(runs[0].citations.map(\.sourceID), [other.id])
        XCTAssertEqual(runs[0].problem, "")
    }

    func testARestoredHomeStartsWithSchedulesPaused() throws {
        let (store, person, _, digest) = try start()
        try store.addSchedule(daily(13), for: digest, of: person, now: noon)
        try store.runNow(digest, for: person, now: noon)
        let code = try store.backupCode(for: person, password: try XCTUnwrap(try store.account(named: "Sam")).password, replace: false)
        let made = try store.prepareBackup(for: person)
        var data = made.header
        for part in made.files { data += try Data(contentsOf: part) }
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let file = elsewhere.appendingPathComponent("backup")
        try data.write(to: file)
        let moved = try HomeStore.prepareRestore(file, code: code, in: elsewhere, key: Data(repeating: 9, count: 32)).install()
        try moved.runDue(now: at(1))
        XCTAssertEqual(try moved.runs(of: person).count, 1, "only the earlier result")
        XCTAssertEqual(try moved.schedules(of: person)[0].state, .paused)
        XCTAssertEqual(try store.schedules(of: person)[0].state, .active)
        try moved.setSchedule(try moved.schedules(of: person)[0].id, active: true, of: person, now: noon)
        try moved.runDue(now: at(1))
        XCTAssertEqual(try moved.runs(of: person).count, 2)
    }

    func testManyResultsFromOneLongTextStayQuick() async throws {
        try await withHome { owner, server, _, _ in
            let text = (0..<60_000).map { $0 % 20_000 == 0 ? "- [ ] open item \($0)" : "an ordinary line of text, number \($0)" }.joined(separator: "\n")
            try await owner.add("Long.md", Data(text.utf8))
            let files = try await owner.files()
            let made = try await owner.object(.post, "/api/digests", ["name": "Long", "files": [try XCTUnwrap(files["Long.md"])]])
            let digest = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
            func ask() async throws -> Double {
                // The fastest of three, so a busy Mac doesn't decide the result.
                var fastest = Double.infinity
                for _ in 0..<3 {
                    let start = Date()
                    try await owner.call(.get, "/api/digests")
                    fastest = min(fastest, Date().timeIntervalSince(start))
                }
                return fastest
            }
            try await owner.call(.post, "/api/digests/\(digest)/run", [:])
            let one = try await ask()
            for _ in 0..<11 { try await owner.call(.post, "/api/digests/\(digest)/run", [:]) }
            let twelve = try await ask()
            XCTAssertLessThan(twelve, one * 4, "one result took \(one) s, twelve took \(twelve) s")
        }
    }

    func testAPersonSchedulesReturnsAndReadsCitedLines() async throws {
        try await withHome { owner, server, fake, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await kim.add("Week.md", Data(self.list.utf8))
            let files = try await kim.files()
            let file = try XCTUnwrap(files["Week.md"])
            try await owner.call(.post, "/api/digests", ["name": "Mine", "files": [file]], expect: 404)
            try await kim.call(.post, "/api/digests", ["name": "None", "files": [String]()], expect: 400)
            let made = try await kim.object(.post, "/api/digests", ["name": "Week", "files": [file]])
            let digest = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
            let theirs = "/api/digests/\(digest)"
            try await owner.add("Owner.md", Data(self.list.utf8))
            let owned = try await owner.files()
            try await owner.call(.put, theirs, ["name": "Mine", "files": [try XCTUnwrap(owned["Owner.md"])]], expect: 404)
            try await kim.call(.put, theirs, ["name": "Week", "files": [try XCTUnwrap(owned["Owner.md"])]], expect: 404)
            try await kim.call(.put, theirs, ["name": "Week", "files": [String]()], expect: 400)
            let changed = try await kim.object(.put, theirs, ["name": "This week", "files": [file]])
            XCTAssertEqual((changed["digests"] as? [[String: Any]])?.map { $0["name"] as? String }, ["This week"])
            let path = theirs + "/schedules"
            for bad in [["frequency": "daily", "zone": "UTC"], ["frequency": "daily", "zone": "Nowhere", "hour": 8, "minute": 0],
                        ["frequency": "once", "zone": "UTC", "at": 1000], ["frequency": "weekly", "zone": "UTC", "hour": 8, "minute": 0, "weekday": 9]] as [[String: Any]] {
                try await kim.call(.post, path, bad, expect: 400)
            }
            try await owner.call(.post, path, ["frequency": "soon", "zone": "UTC"], expect: 404)
            try await kim.call(.post, path, ["frequency": "soon", "zone": "UTC"])
            try server.store.runDue(now: Date().addingTimeInterval(30))
            let view = try await kim.object(.get, "/api/digests")
            let runs = try XCTUnwrap(view["runs"] as? [[String: Any]])
            XCTAssertEqual(runs.count, 1)
            XCTAssertEqual((runs[0]["lines"] as? [[String: Any]])?.map { $0["text"] as? String }, ["- [ ] renew permit", "- [ ] call the school"])
            XCTAssertEqual((view["schedules"] as? [[String: Any]])?.first?["state"] as? String, "done")
            let owners = try await owner.object(.get, "/api/digests")
            for part in ["digests", "schedules", "runs"] { XCTAssertEqual((owners[part] as? [Any])?.count, 0) }
            let id = try XCTUnwrap(runs[0]["id"] as? Int)
            try await owner.call(.delete, "/api/runs/\(id)")
            try await kim.call(.delete, "/api/files/\(file)")
            let after = try await kim.object(.get, "/api/digests")
            let lines = try XCTUnwrap((after["runs"] as? [[String: Any]])?.first?["lines"] as? [[String: Any]])
            XCTAssertEqual(lines.count, 2)
            XCTAssertTrue(lines.allSatisfy { $0["text"] == nil }, "a removed file leaves no excerpts")
            let sent = await fake.requests
            XCTAssertEqual(sent.count, 0)
        }
    }
}
