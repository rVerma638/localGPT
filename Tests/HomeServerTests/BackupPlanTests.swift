import Foundation
import XCTest
@testable import HomeServer

/// Automatic backups, with made-up homes and temporary folders only.
final class BackupPlanTests: HomeTestCase {
    private let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    private let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        for folder in [place, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws {
        for folder in [place, other] { try? FileManager.default.removeItem(at: folder) }
        try super.tearDownWithError()
    }

    private struct Stop: Error {}

    private func home(keep: Int = 2) throws -> (store: HomeStore, owner: Account, code: String) {
        let store = try HomeStore(folder: folder, key: key)
        let password = try PasswordHash("correct horse battery")
        let owner = try store.createOwner(name: "Sam", password: password)
        let code = try store.backupCode(for: owner.id, password: password, replace: false)
        try store.setBackupPlan(try BackupPlan.checked(folder: place.path, every: .day, keep: keep, home: folder), by: owner.id)
        return (store, owner, code)
    }

    private func files(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    private func say(_ text: String, _ store: HomeStore, _ owner: Account) throws {
        _ = try store.chats(of: owner).create(provider: UUID(), named: "Fake", model: "small", prompt: text)
    }

    /// The chats in a kept backup, opened as a new Mac would.
    private func restored(_ file: String, _ code: String) throws -> [String] {
        let folder = other.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try HomeStore.prepareRestore(place.appendingPathComponent(file), code: code, in: folder, key: Data(repeating: 9, count: 32)).install()
        XCTAssertNil(try store.backupPlan().plan, "two Macs must not tidy the same folder")
        let owner = try XCTUnwrap(try store.account(named: "Sam")?.account)
        return try store.chats(of: owner).chats().map(\.title).sorted()
    }

    func testTheNewestAreKeptAndCanBeRestored() throws {
        let (store, owner, code) = try home()
        // Someone's own files in the same folder, one of them named like a backup.
        try Data("mine".utf8).write(to: place.appendingPathComponent("localGPT Home 2020-01-01 00.00.00.localgpthome"))
        for day in 1...4 {
            try say("Day \(day)", store, owner)
            try store.keepBackup(now: start.addingTimeInterval(Double(day) * 86_400))
        }
        let shelf = try store.backupPlan().shelf
        XCTAssertEqual(shelf.kept.count, 2)
        XCTAssertNil(shelf.problem)
        XCTAssertEqual(try files(place), (["localGPT Home 2020-01-01 00.00.00.localgpthome"] + shelf.kept.map(\.name)).sorted())
        XCTAssertEqual(try restored(shelf.kept[0].name, code), ["Day 1", "Day 2", "Day 3"])
        XCTAssertEqual(try restored(shelf.kept[1].name, code), ["Day 1", "Day 2", "Day 3", "Day 4"])
        XCTAssertThrowsError(try restored(shelf.kept[1].name, PrintedCode.random()))
        let mode = try FileManager.default.attributesOfItem(atPath: place.appendingPathComponent(shelf.kept[1].name).path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(try store.backupState().last, start.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(try files(folder).filter { !$0.hasSuffix(".db") }, [], "the working copies are removed")
    }

    func testABadBackupNeverTakesThePlaceOfAGoodOne() throws {
        let (store, owner, code) = try home(keep: 1)
        try say("Good", store, owner)
        try store.keepBackup(now: start)
        let good = try XCTUnwrap(try store.backupPlan().shelf.kept.first)
        try say("Later", store, owner)
        func fails(_ say: String, step: @escaping (String, URL) throws -> Void) throws {
            XCTAssertThrowsError(try store.keepBackup(now: start.addingTimeInterval(86_400), step: step)) { XCTAssertTrue($0 is HomeError) }
            let shelf = try store.backupPlan().shelf
            XCTAssertEqual(shelf.kept, [good], say)
            XCTAssertNotNil(shelf.problem, say)
            XCTAssertEqual(try files(place), [good.name], say)
            XCTAssertEqual(try store.backupState().last, start, say)
        }
        for offset in [5, 60, 5_000, -100] {
            try fails("a byte changed on the disk") { at, file in
                guard at == "written" else { return }
                var data = try Data(contentsOf: file)
                data[offset < 0 ? data.count + offset : offset] ^= 1
                try data.write(to: file)
            }
        }
        try fails("cut short") { at, file in
            if at == "written" { try Data(contentsOf: file).dropLast(9).write(to: file) }
        }
        try fails("the disk filled up") { at, _ in if at == "written" { throw CocoaError(.fileWriteOutOfSpace) } }
        try fails("a failure after the check") { at, _ in if at == "checked" { throw Stop() } }
        XCTAssertEqual(try restored(good.name, code), ["Good"])
        // The next one that works replaces it.
        try store.keepBackup(now: start.addingTimeInterval(90_000))
        let shelf = try store.backupPlan().shelf
        XCTAssertNil(shelf.problem)
        XCTAssertEqual(try files(place), shelf.kept.map(\.name))
        XCTAssertEqual(try restored(shelf.kept[0].name, code), ["Good", "Later"])
    }

    func testAMissingFolderIsNotMadeAndFilesThatChangedAreLeft() throws {
        let (store, owner, _) = try home(keep: 1)
        try store.keepBackup(now: start)
        let first = try XCTUnwrap(try store.backupPlan().shelf.kept.first)
        // The disk is taken away and comes back.
        let away = other.appendingPathComponent("away")
        try FileManager.default.moveItem(at: place, to: away)
        XCTAssertThrowsError(try store.keepBackup(now: start.addingTimeInterval(86_400)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
        XCTAssertEqual(try store.backupPlan().shelf.kept, [first])
        try FileManager.default.moveItem(at: away, to: place)
        // Someone put something else under the name.
        try Data("not a backup".utf8).write(to: place.appendingPathComponent(first.name))
        try store.keepBackup(now: start.addingTimeInterval(90_000))
        XCTAssertEqual(try files(place).count, 2)
        XCTAssertEqual(try store.backupPlan().shelf.kept.count, 1)
        // Another folder starts afresh and leaves the old one alone.
        try store.setBackupPlan(try BackupPlan.checked(folder: other.path, every: .week, keep: 1, home: folder), by: owner.id)
        try store.keepBackup(now: start.addingTimeInterval(200_000))
        XCTAssertEqual(try files(place).count, 2)
        XCTAssertEqual(try files(other).count, 1)
    }

    /// The same name and length say nothing about what is in a file.
    func testAReplacementOfTheSameLengthIsNotDeleted() throws {
        let (store, _, _) = try home(keep: 1)
        try store.keepBackup(now: start)
        let first = try XCTUnwrap(try store.backupPlan().shelf.kept.first), file = place.appendingPathComponent(first.name)
        let theirs = Data(repeating: 7, count: first.size)
        try theirs.write(to: file)
        try store.keepBackup(now: start.addingTimeInterval(86_400))
        XCTAssertEqual(try Data(contentsOf: file), theirs)
        XCTAssertFalse(try store.backupPlan().shelf.kept.contains(first), "it isn't a backup any more")

        // One changed byte is enough, also with the old time on the file.
        let second = try XCTUnwrap(try store.backupPlan().shelf.kept.first), next = place.appendingPathComponent(second.name)
        let time = try FileManager.default.attributesOfItem(atPath: next.path)[.modificationDate] as? Date
        var data = try Data(contentsOf: next)
        data[data.count / 2] ^= 1
        let handle = try FileHandle(forWritingTo: next)
        try handle.write(contentsOf: data)
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: try XCTUnwrap(time)], ofItemAtPath: next.path)
        try store.keepBackup(now: start.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(try Data(contentsOf: next), data)

        // A link to the real backup isn't the backup.
        let third = try XCTUnwrap(try store.backupPlan().shelf.kept.first), link = place.appendingPathComponent(third.name)
        try FileManager.default.moveItem(at: link, to: other.appendingPathComponent("moved"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other.appendingPathComponent("moved"))
        try store.keepBackup(now: start.addingTimeInterval(3 * 86_400))
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try files(other), ["moved"])
        // An untouched one still goes.
        try store.keepBackup(now: start.addingTimeInterval(4 * 86_400))
        XCTAssertEqual(try files(place).count, 4)
        XCTAssertEqual(try store.backupPlan().shelf.kept.count, 1)
    }

    func testNothingIsDeletedThatChangedAfterItWasRead() throws {
        let (store, sam, _) = try home(keep: 1)
        try store.keepBackup(now: start)
        let first = try XCTUnwrap(try store.backupPlan().shelf.kept.first), file = place.appendingPathComponent(first.name)
        let theirs = Data(repeating: 7, count: first.size)
        try store.keepBackup(now: start.addingTimeInterval(86_400)) { at, found in
            guard at == "pruning" else { return }
            XCTAssertEqual(found, file)
            try FileManager.default.removeItem(at: file)
            try theirs.write(to: file)
        }
        XCTAssertEqual(try Data(contentsOf: file), theirs)
        try FileManager.default.removeItem(at: file)
        try store.keepBackup(now: start.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(try files(place).count, 1)

        // The owner's newest choice counts, also between the new backup and the deleting.
        let choices: [(String, () throws -> Void)] = [
            ("more to keep", { try store.setBackupPlan(try BackupPlan.checked(folder: self.place.path, every: .day, keep: 5, home: self.folder), by: sam.id) }),
            ("backups off", { try store.setBackupPlan(nil, by: sam.id) })
        ]
        for (index, (name, choose)) in choices.enumerated() {
            try store.setBackupPlan(try BackupPlan.checked(folder: place.path, every: .day, keep: 1, home: folder), by: sam.id)
            let before = try files(place)
            var asked = false
            try store.keepBackup(now: start.addingTimeInterval(Double(3 + index) * 86_400)) { at, _ in
                guard at == "pruning" else { return }
                asked = true
                try choose()
            }
            XCTAssertTrue(asked, name)
            XCTAssertEqual(try files(place).count, before.count + 1, name)
        }
    }

    /// A hidden file someone else left under the name that earlier builds used is neither written over nor removed.
    func testAFileThatWasThereBeforeIsLeftAlone() throws {
        let (store, _, _) = try home(keep: 1)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "localGPT Home " + format.string(from: start) + ".localgpthome"
        let theirs = place.appendingPathComponent("." + name + ".partial"), mine = Data("mine".utf8)
        try mine.write(to: theirs)
        try store.keepBackup(now: start)
        XCTAssertEqual(try Data(contentsOf: theirs), mine)
        // Nor one that appears under the final name at the last moment.
        XCTAssertThrowsError(try store.keepBackup(now: start.addingTimeInterval(86_400)) { at, file in
            guard at == "checked" else { return }
            try mine.write(to: self.place.appendingPathComponent("localGPT Home " + format.string(from: self.start.addingTimeInterval(86_400)) + ".localgpthome"))
        })
        XCTAssertEqual(try files(place).count, 3)
        XCTAssertEqual(try store.backupPlan().shelf.kept.map(\.name), [name])
    }

    /// Home stopped after the file got its name and before that was saved.
    func testAnUnfinishedBackupCountsOnlyWhenItIsWhole() throws {
        for whole in [true, false] {
            let (store, _, _) = try home(keep: 5)
            try store.keepBackup(now: start)
            var shelf = try store.backupPlan().shelf
            let made = shelf.kept.removeLast(), file = place.appendingPathComponent(made.name)
            shelf.pending = made
            let saved = String(decoding: try JSONEncoder().encode(shelf), as: UTF8.self)
            try store.db.locked { try store.db.execute("UPDATE setting SET value = ? WHERE name = 'backupShelf'", [.text(saved)]) }
            if !whole { try Data(repeating: 7, count: made.size).write(to: file) }
            try store.keepBackup(now: start.addingTimeInterval(86_400))
            XCTAssertEqual(try store.backupPlan().shelf.kept.contains(made), whole)
            XCTAssertEqual(try files(place).count, 2)
            for old in try files(place) { try FileManager.default.removeItem(at: place.appendingPathComponent(old)) }
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Goes on from a copy of both folders taken at each point, as after a crash there.
    func testACrashAtAnyPointKeepsAGoodBackup() throws {
        let (store, owner, code) = try home(keep: 1)
        try say("Good", store, owner)
        try store.keepBackup(now: start)
        try say("Later", store, owner)
        var copies: [(point: String, home: URL, place: URL)] = []
        try store.keepBackup(now: start.addingTimeInterval(86_400)) { point, _ in
            let copy = self.other.appendingPathComponent("crash-" + point)
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            for (from, name) in [(self.folder, "home"), (self.place, "place")] {
                try FileManager.default.copyItem(at: from, to: copy.appendingPathComponent(name))
            }
            copies.append((point, copy.appendingPathComponent("home"), copy.appendingPathComponent("place")))
        }
        XCTAssertEqual(copies.map(\.point), ["written", "checked", "kept", "pruning"])
        for copy in copies {
            try FileManager.default.removeItem(at: place)
            try FileManager.default.copyItem(at: copy.place, to: place)
            let whole = try files(place).filter { !$0.hasPrefix(".") }
            XCTAssertFalse(whole.isEmpty, copy.point)
            for file in whole { XCTAssertTrue(try restored(file, code).contains("Good"), copy.point) }
            HomeStore.clearScratch(in: copy.home)
            let again = try HomeStore(folder: copy.home, key: key)
            try again.keepBackup(now: start.addingTimeInterval(2 * 86_400))
            let kept = try again.backupPlan().shelf.kept
            XCTAssertEqual(kept.count, 1, copy.point)
            XCTAssertEqual(try files(place), kept.map(\.name), "nothing half made is left after \(copy.point)")
            XCTAssertEqual(try restored(kept[0].name, code), ["Good", "Later"], copy.point)
        }
    }

    func testABackupThatOutlivedItsSettingsIsThrownAway() throws {
        let (store, sam, _) = try home()
        let password = try XCTUnwrap(try store.account(named: "Sam")).password
        let alex = try store.useLink(try store.invite(name: "Alex", role: .admin, by: sam.id).link, password: password)
        let changes: [(String, () throws -> Void)] = [
            ("a new code", { _ = try store.backupCode(for: sam.id, password: password, replace: true) }),
            ("fewer to keep", { try store.setBackupPlan(try BackupPlan.checked(folder: self.place.path, every: .day, keep: 1, home: self.folder), by: sam.id) }),
            ("a new owner", { _ = try store.takeOver(alex.id, code: try store.makeRecoveryCode(by: sam.id, password: password)) })
        ]
        for (name, change) in changes {
            var changed = false
            XCTAssertThrowsError(try store.keepBackup(now: start) { at, _ in
                guard at == "checked" else { return }
                try change()
                changed = true
            }, name)
            XCTAssertTrue(changed, name)
            XCTAssertEqual(try files(place), [], name)
        }
        // The earlier owner chose the folder and knows the code, so both end with the takeover.
        XCTAssertNil(try store.backupPlan().plan)
        XCTAssertThrowsError(try store.keepBackup(now: start))
        XCTAssertThrowsError(try store.setBackupPlan(BackupPlan(folder: place.path, every: .day, keep: 1), by: sam.id))
        XCTAssertThrowsError(try store.setBackupPlan(BackupPlan(folder: place.path, every: .day, keep: 1), by: alex.id), "there is no code yet")
    }

    func testWhenABackupIsDue() {
        let daily = BackupPlan(folder: "/", every: .day, keep: 1), weekly = BackupPlan(folder: "/", every: .week, keep: 1)
        var shelf = BackupShelf()
        XCTAssertTrue(shelf.isDue(daily, now: start))
        shelf.kept = [.init(name: "a", made: start, size: 1)]
        XCTAssertFalse(shelf.isDue(daily, now: start.addingTimeInterval(86_399)))
        XCTAssertTrue(shelf.isDue(daily, now: start.addingTimeInterval(86_400)))
        XCTAssertFalse(shelf.isDue(weekly, now: start.addingTimeInterval(86_400)))
        XCTAssertTrue(shelf.isDue(weekly, now: start.addingTimeInterval(7 * 86_400)))
        XCTAssertTrue(shelf.isDue(weekly, now: start.addingTimeInterval(-1)), "the clock was wrong")
        // After a failure it tries again each hour.
        (shelf.problem, shelf.tried) = ("Full", start.addingTimeInterval(86_400))
        XCTAssertFalse(shelf.isDue(daily, now: start.addingTimeInterval(86_400 + 3_599)))
        XCTAssertTrue(shelf.isDue(daily, now: start.addingTimeInterval(86_400 + 3_600)))
    }

    func testOnlyTheOwnerSetsItAndNothingSecretIsShown() async throws {
        try await withHome { owner, server, _, _ in
            let path = "/api/backup/plan"
            let form: [String: Any] = ["folder": self.place.path, "every": "day", "keep": 2]
            try await owner.call(.put, path, form, expect: 409)
            let made = try await owner.object(.post, "/api/backup/code", ["current": "correct horse battery"])
            let code = try XCTUnwrap(made["code"] as? String)
            let alex = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await alex.call(.put, path, form, expect: 403)
            try await alex.call(.get, path, expect: 403)
            try await alex.call(.post, path + "/run", [:], expect: 403)
            for wrong in [["folder": "Backups"], ["folder": self.folder.path], ["folder": self.place.path + "/none"], ["keep": 0], ["keep": 61], ["every": "hour"]] as [[String: Any]] {
                let status = (wrong["folder"] as? String)?.hasSuffix("/none") == true ? 409 : 400
                try await owner.call(.put, path, form.merging(wrong) { $1 }, expect: status)
            }
            try await owner.call(.post, path + "/run", [:], expect: 404)

            owner.received = ""
            try await owner.call(.put, path, form)
            let view = try await owner.object(.post, path + "/run", [:])
            let plan = try XCTUnwrap(view["plan"] as? [String: Any])
            XCTAssertEqual((plan["kept"] as? [Any])?.count, 1)
            XCTAssertNil(plan["problem"])
            XCTAssertEqual(plan["sameDisk"] as? Bool, true)
            // A second run at the same moment is refused.
            let first = await server.backups.begin()
            XCTAssertTrue(first)
            try await owner.call(.post, path + "/run", [:], expect: 409)
            await server.backups.end()

            try FileManager.default.removeItem(at: self.place)
            try await owner.call(.post, path + "/run", [:], expect: 409)
            let failed = try await owner.object(.get, path)
            let problem = try XCTUnwrap((failed["plan"] as? [String: Any])?["problem"] as? String)
            XCTAssertFalse(problem.contains(self.place.path))
            let events = try await owner.call(.get, "/api/admin/activity") as? [[String: Any]]
            XCTAssertTrue(Set(events?.compactMap { $0["kind"] as? String } ?? []).isSuperset(of: ["backupPlanChanged", "backupKept"]))
            let activity = "\(events ?? [])"
            XCTAssertFalse(activity.contains(self.place.path))
            for text in [code, secret, self.key.base64EncodedString()] { XCTAssertFalse(owner.received.contains(text)) }
            try await owner.call(.delete, path, expect: 204)
            let off = try await owner.object(.get, path)
            XCTAssertNil(off["plan"])
        }
    }
}
