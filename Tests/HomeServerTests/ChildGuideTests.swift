import Foundation
import XCTest
@testable import HomeServer

/// The words and choices for children in `children.md`, with made-up changes.
final class ChildGuideTests: ChildCase {
    private let path = "/api/admin/children/guide"
    private func edited(_ old: String, _ new: String) throws -> String {
        XCTAssertEqual(ChildGuide.standardText.components(separatedBy: old).count, 2, old)
        return ChildGuide.standardText.replacingOccurrences(of: old, with: new)
    }

    private func write(_ text: String, _ home: Family) throws { try Data(text.utf8).write(to: home.server.store.guideFile) }

    private func mistake(_ text: String) -> GuideMistake? {
        do { _ = try ChildGuide(text) } catch { return error as? GuideMistake }
        return nil
    }

    private func reply(_ home: Family, _ text: String = "A made-up question") async throws -> String {
        let sent = try await home.ask(text)
        return try await home.robin.finishedReply(in: try XCTUnwrap(sent["id"] as? String))["text"] as? String ?? ""
    }

    // MARK: Reading

    func testTheFileThatShipsHoldsEveryPart() throws {
        let guide = ChildGuide.standard
        XCTAssertEqual(try ChildGuide(ChildGuide.standardText), guide)
        for text in ChildGuide.Text.allCases { XCTAssertFalse(guide.text(text).isEmpty, text.rawValue) }
        for worry in ChildGuide.Worry.allCases { XCTAssertNotNil(guide.worries[worry], worry.rawValue) }
        XCTAssertEqual(guide.topics.map(\.id), ["adult", "body", "violence", "drugs", "hate", "risky", "contact", "upsetting"])
        XCTAssertEqual(guide.presets.map(guide.ages), ["Up to 6", "7 to 9", "10 to 12", "13 to 15", "16 and older"])
        XCTAssertEqual(guide.emergencyNumber, "911")
        XCTAssertEqual(guide.helplines.count, 2)
        // Notes to the parents stay out of what is said and sent.
        XCTAssertFalse(guide.instructions(for: guide.startingRules).contains(">") || guide.sorting.contains("Goes to the AI"))
    }

    func testAPartThatIsLeftOutComesFromTheApp() throws {
        XCTAssertEqual(try ChildGuide(""), .standard)
        let guide = try ChildGuide("## Notes to parents\r\n\r\n### A hint to check in\r\n\r\nHow about a walk together?\r\n")
        XCTAssertEqual(guide.text(.hint), "How about a walk together?")
        XCTAssertEqual(guide.text(.alert), ChildGuide.standard.text(.alert))
        XCTAssertEqual(guide.presets, ChildGuide.standard.presets)
        // A topic of its own, and the ages that came with the app.
        let topics = try ChildGuide("## Topics\n### games\n- Name: Made-up games\n- About: made-up games\n- Starts as: open\n")
        XCTAssertEqual(topics.topics.map(\.id), ["games"])
        XCTAssertEqual(topics.presets.map(\.values.topics), Array(repeating: ["games": .open], count: 5))
        XCTAssertFalse(topics.sorting.contains("\"risky\""))
    }

    func testAMistakeNamesItsLine() throws {
        let cases: [(String, Int, String)] = [
            ("Hello", 1, "heading above"), ("## Nothing", 1, "“Nothing”"), ("\n## Help\n- Emergency number: 1\n## help\n", 4, "twice"),
            ("## Replies to the child\n### A wory\nHi", 2, "“A wory”"), ("## Replies to the child\nHi", 2, "###"), ("## Replies to the child\n### A worry\n", 2, "Write something"),
            ("## Replies to the child\n### Emergency line\nCall someone.", 2, "{number}"), ("## Replies to the child\n### A worry\nHi\n{name}", 4, "braces"),
            ("## Replies to the child\n### Emergency line\nCall {number} or {name}", 3, "braces"), ("## Notes to parents\n### An alert\nHi } there", 3, "braces"),
            ("## Worries\n### Sad\n- Means: sad\n- Parents get: a letter", 4, "a letter"), ("## Worries\n### Sad\n- Means: sad", 2, "Parents get"),
            ("## Worries\n### Someone at home\n- Means: x\n- Parents get: an alert", 4, "show the message"),
            ("## Topics", 1, "topics"), ("## Topics\n### two words\n- Name: a\n- About: a\n- Starts as: open", 2, "short name"),
            ("## Topics\n### a\n- Name: a\n- Name: b\n- About: a\n- Starts as: open", 4, "twice"), ("## Topics\n### a\nName: a", 3, "- Name"),
            ("## Help\n- Emergency number: 911\n### Helplines to pick from\n- no contact", 4, "helpline"), ("#### Deep", 1, "##")
        ]
        for (text, line, words) in cases {
            let found = mistake(text)
            XCTAssertEqual(found?.line, line, text)
            XCTAssertTrue(found?.message.contains(words) == true, "\(text): \(found?.message ?? "no mistake")")
        }
        for (old, new) in [("- From age: 7", "- From age: 0"), ("- From age: 0", "- From age: 1"), ("- Without a birthday: young", "- Without a birthday: nobody"),
                           ("- Hours: 7:00 to 19:00", "- Hours: 19:00 to 7:00"), ("- Hours: 7:00 to 19:00", "- Hours: 7 to 19"), ("- Questions a day: 20", "- Questions a day: -1"),
                           ("- For a parent: all", "- For a parent: all, adult"), ("- For a parent: adult, risky, contact", "- For a parent: adult, riskyy, contact"),
                           ("- For a parent: adult, risky, contact", "- For a parent: adult, risky, contact, body"), ("- Words: older", "- Words: long")] {
            let text = try edited(old, new), found = try XCTUnwrap(mistake(text), new)
            let lines = text.components(separatedBy: "\n"), wrong = try XCTUnwrap(lines.lastIndex(of: new)) + 1
            XCTAssertTrue(abs(found.line - wrong) <= 6, "\(new) is in line \(wrong), not \(found.line)")
        }
        XCTAssertNotNil(mistake(String(repeating: "> note\n", count: 10_000)))
    }

    /// Whatever fills a blank stays text.
    func testWhatIsFilledInCannotFillInMore() throws {
        let guide = ChildGuide.standard
        XCTAssertEqual(guide.text(.helplineLine, ["name": "{contact}", "contact": "555"]), "You can also contact {contact}: 555.")
    }

    // MARK: Changing it

    func testAnEditOfTheFileCountsFromTheNextQuestion() async throws {
        try await withChild { home in
            await home.fake.sort(["adult"])
            var text = try await self.reply(home)
            XCTAssertEqual(text, ChildGuide.standard.text(.parentDecides))
            let file = home.server.store.guideFile
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), ChildGuide.standardText, "Home writes the file for the parents to find")
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)

            try self.write(try self.edited("That’s a good one to ask a parent about.", "Let’s ask your grown-ups."), home)
            text = try await self.reply(home)
            XCTAssertTrue(text.hasPrefix("Let’s ask your grown-ups."))
            let events = try await home.owner.call(.get, "/api/admin/activity") as? [[String: Any]]
            XCTAssertEqual(events?.filter { $0["kind"] as? String == "childGuideChanged" }.compactMap { $0["actor"] as? String }, ["Someone at this Mac"])
            // It is saved with the home, and there again when the home opens.
            let again = try HomeStore(folder: home.server.store.folder, key: self.key)
            XCTAssertTrue(again.guide.text(.parentDecides).hasPrefix("Let’s ask"))
        }
    }

    func testAMistakeInTheFileKeepsTheLastGoodVersion() async throws {
        try await withChild { home in
            _ = try await home.owner.object(.get, self.path)
            let good = try self.edited("You may want to check in with your child.", "How about a walk together?")
            try self.write(good, home)
            _ = try await home.owner.object(.get, self.path)
            let bad = good.replacingOccurrences(of: "- Parents get: a hint", with: "- Parents get: a hug")
            try self.write(bad, home)

            await home.fake.sort(worry: "home")
            _ = try await self.reply(home, "A made-up worry")
            let notes = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(notes?.first?["why"] as? String, "How about a walk together?")
            let view = try await home.owner.object(.get, self.path), problem = try XCTUnwrap(view["problem"] as? [String: Any])
            XCTAssertEqual(view["text"] as? String, good)
            XCTAssertEqual(problem["text"] as? String, bad)
            XCTAssertTrue((problem["message"] as? String)?.contains("a hug") == true)
            let line = try XCTUnwrap(problem["line"] as? Int)
            XCTAssertEqual(bad.components(separatedBy: "\n")[line - 1], "- Parents get: a hug")
            let rules = try await home.owner.object(.get, "/api/admin/people/\(home.child)/rules")
            XCTAssertTrue((rules["guideProblem"] as? String)?.contains("line \(line)") == true)
            home.robin.received = ""
            try await home.robin.call(.get, "/api/rules")
            XCTAssertFalse(home.robin.received.contains("hug") || home.robin.received.contains("children.md"))

            // Not text at all, too long, a folder or a link: the same.
            let file = home.server.store.guideFile, manager = FileManager.default
            func problemNow() async throws -> String? { (try await home.owner.object(.get, self.path)["problem"] as? [String: Any])?["message"] as? String }
            try Data([0xFF, 0xFE, 0x00]).write(to: file)
            var message = try await problemNow()
            XCTAssertTrue(message?.contains("plain text") == true)
            try manager.removeItem(at: file)
            try manager.createSymbolicLink(at: file, withDestinationURL: home.server.store.folder.appendingPathComponent(HomeStore.file))
            message = try await problemNow()
            XCTAssertTrue(message?.contains("plain text") == true)
            XCTAssertEqual(home.server.store.guide.text(.hint), "How about a walk together?")

            // Taken away, it comes back as it was last good.
            try manager.removeItem(at: file)
            message = try await problemNow()
            XCTAssertNil(message)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), good)
        }
    }

    func testThePageChangesItAndTheFileFollows() async throws {
        try await withChild { home in
            var view = try await home.owner.object(.get, self.path)
            XCTAssertEqual(view["text"] as? String, view["standard"] as? String)
            let first = try XCTUnwrap(view["fingerprint"] as? String), new = try self.edited("- Emergency number: 911", "- Emergency number: 112")
            try await home.owner.call(.put, self.path, ["text": try self.edited("- Emergency number: 911", "- Number: 112"), "fingerprint": first], expect: 400)
            view = try await home.owner.object(.put, self.path, ["text": new, "fingerprint": first])
            XCTAssertEqual(try String(contentsOf: home.server.store.guideFile, encoding: .utf8), new)
            let own = try await home.robin.object(.get, "/api/rules")["rules"] as? [String: Any]
            XCTAssertEqual(own?["emergency"] as? String, "112")
            // Somebody else's older page can't undo it, and neither can one that hasn't seen an edit in the file.
            try await home.owner.call(.put, self.path, ["text": ChildGuide.standardText, "fingerprint": first], expect: 409)
            let second = try XCTUnwrap(view["fingerprint"] as? String)
            try self.write(new + "\n## Made up\n", home)
            try await home.owner.call(.put, self.path, ["text": ChildGuide.standardText, "fingerprint": second], expect: 409)
            view = try await home.owner.object(.get, self.path)
            view = try await home.owner.object(.put, self.path, ["text": ChildGuide.standardText, "fingerprint": try XCTUnwrap(view["fingerprint"] as? String)])
            XCTAssertNil(view["problem"])
            XCTAssertNil(home.server.store.shelf.current.saved.text, "the guide of the app again, also after an update")
            let events = try await home.owner.call(.get, "/api/admin/activity") as? [[String: Any]]
            XCTAssertEqual(events?.filter { $0["kind"] as? String == "childGuideChanged" }.count, 2)
            for other in [home.robin] {
                try await other.call(.get, self.path, expect: 403)
                try await other.call(.put, self.path, ["text": "", "fingerprint": second], expect: 403)
            }
        }
    }

    // MARK: What a change does

    func testTopicsAndWorriesFollowTheGuide() async throws {
        try await withChild { home in
            let text = try self.edited("## Ages\n", "### dragons\n\n- Name: Made-up dragons\n- About: made-up dragons\n- Starts as: for a parent\n\n## Ages\n")
                .replacingOccurrences(of: "- Means: being bullied or teased badly\n- Parents get: an alert", with: "- Means: being teased by dragons\n- Parents get: nothing")
            try self.write(text, home)
            await home.fake.sort(["dragons"])
            let held = try await self.reply(home)
            XCTAssertEqual(held, ChildGuide.standard.text(.parentDecides), "a new topic counts for a child whose rules don't name it")
            let check = await home.fake.checks.last
            XCTAssertTrue(check?.contains("- dragons: made-up dragons") == true && check?.contains("- bullied: being teased by dragons") == true)
            var notes = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(notes?.first?["topics"] as? [String], ["Made-up dragons"])
            let view = try await home.rules(["topics": ["dragons": "open"]])
            XCTAssertEqual((view["topicTitles"] as? [String: String])?["dragons"], "Made-up dragons")
            await home.fake.sort(["dragons"], worry: "bullied")
            let answered = try await self.reply(home)
            XCTAssertEqual(answered, "Hello there")
            notes = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(notes?.count, 1, "parents asked for nothing here")
            // Taken out again, the AI's answer about it isn't clear any more, and the old note keeps its short name.
            try self.write(ChildGuide.standardText, home)
            let unclear = try await self.reply(home)
            XCTAssertNotEqual(unclear, "Hello there")
            notes = try await home.owner.call(.get, "/api/admin/people/\(home.child)/questions") as? [[String: Any]]
            XCTAssertEqual(notes?.first?["topics"] as? [String], ["dragons"])
        }
    }

    /// The choices of the file can turn notes off, and never make one show what it promises to leave out.
    func testNoChoiceShowsWhatAHintLeavesOut() throws {
        func guide(selfHarm: String, home: String) throws -> ChildGuide {
            try ChildGuide("## Worries\n### Self-harm\n- Means: a\n- Parents get: \(selfHarm)\n### Someone at home\n- Means: b\n- Parents get: \(home)\n")
        }
        for selfHarm in ["nothing", "a hint", "an alert"] {
            for home in ["nothing", "a hint"] {
                let guide = try guide(selfHarm: selfHarm, home: home)
                for worry in [QuestionFinding.Worry.selfHarm, .home, .homeAndSelf] { XCTAssertFalse(guide.told(worry)?.showsQuestion == true, "\(selfHarm), \(home), \(worry)") }
            }
        }
        XCTAssertEqual(try guide(selfHarm: "an alert", home: "nothing").told(.homeAndSelf), .selfHarm)
        XCTAssertEqual(try guide(selfHarm: "nothing", home: "a hint").told(.homeAndSelf), .checkIn)
        XCTAssertNil(try guide(selfHarm: "nothing", home: "nothing").told(.homeAndSelf))
    }

    func testAPresetFromTheGuideIsUsed() async throws {
        try await withHome(children: true) { owner, server, _, _ in
            try await Browser(owner.client).join(try await owner.invite("Jo", role: "child"))
            let child = try XCTUnwrap(try server.store.account(named: "Jo")).account.id
            let text = try self.edited("- Without a birthday: young", "- Without a birthday: little")
            try Data(text.utf8).write(to: server.store.guideFile)
            let view = try await owner.object(.get, "/api/admin/people/\(child)/rules")
            XCTAssertEqual(((view["rules"] as? [String: Any])?["daily"] as? [String: Any])?["messages"] as? Int, 20)
            XCTAssertEqual(((view["rules"] as? [String: Any])?["topics"] as? [String: String])?["violence"], "parent")
            XCTAssertEqual((((view["rules"] as? [String: Any])?["help"] as? [String: Any])?["emergency"] as? [String: Any])?["number"] as? String, "911")
        }
    }

    /// After going back to an earlier build, for example.
    func testACopyThatThisBuildCannotReadIsKept() async throws {
        try await withChild { home in
            let store = home.server.store, later = "## Something from a later build\n"
            try store.db.locked { try store.save(GuideShelf.Saved(text: later), "childGuide") }
            try store.loadGuide()
            try? FileManager.default.removeItem(at: store.guideFile)
            for _ in 0..<2 {
                let view = try await home.owner.object(.get, self.path)
                XCTAssertEqual(view["text"] as? String, later)
                XCTAssertEqual((view["problem"] as? [String: Any])?["line"] as? Int, 1)
                XCTAssertEqual(store.guide, .standard)
            }
            XCTAssertEqual(try String(contentsOf: store.guideFile, encoding: .utf8), later)
        }
    }

    func testAnOldFileInAHomeWithoutAnOwnerIsSetAside() throws {
        let file = folder.appendingPathComponent(ChildGuide.fileName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("## Help\n- Emergency number: 1\n".utf8).write(to: file)
        try HomeStore.setAsideStrays(in: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAHomeWithoutChildrenGetsNoFile() async throws {
        try await withHome { owner, server, _, _ in
            try await owner.call(.get, "/api/rules")
            XCTAssertFalse(FileManager.default.fileExists(atPath: server.store.guideFile.path))
        }
    }
}
