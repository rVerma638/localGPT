import Foundation
import XCTest
@testable import HomeServer

final class DiagnosticsTests: HomeTestCase {
    /// Everything a person typed, and everything that names someone or something, stays out.
    func testNothingPrivateIsInIt() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Quillfeather"))
            try await owner.call(.patch, "/api/admin/providers/\(provider)", ["name": "Marigold Models"])
            try await owner.call(.put, "/api/admin/instructions", ["text": "Always mention periwinkles."])
            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Is the zeppelin ready?"])
            let id = try XCTUnwrap(chat["id"] as? String)
            _ = try await kim.finishedReply(in: id)
            try await kim.call(.patch, "/api/chats/\(id)", ["title": "Zeppelin plans"])
            try await kim.add("Harbourlight.md", Data("- [ ] polish the sextant\n".utf8))
            try await kim.call(.post, "/api/facts", ["title": "Gate", "text": "The gate code is 90210."])
            let files = try await kim.files(), file = try XCTUnwrap(files["Harbourlight.md"])
            let made = try await kim.object(.post, "/api/digests", ["name": "Applewhistle", "files": [file]])
            let digest = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
            try await kim.call(.post, "/api/digests/\(digest)/run", [:])
            try await kim.call(.post, "/api/digests/\(digest)/schedules", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "Pacific/Chatham"])
            let code = try await owner.object(.post, "/api/backup/code", ["current": "correct horse battery"])
            let people = try server.store.people(), saved = try server.store.providers()[0]
            let seeds = ["Quillfeather", "Marigold", "periwinkle", "Zeppelin", "Harbourlight", "sextant", "90210", "Gate", "Applewhistle", "Chatham", "Sam", "small",
                         secret, String(secret.suffix(4)), "correct horse battery", "a family password", try XCTUnwrap(code["code"] as? String), saved.address.absoluteString,
                         "localhost", "127.0.0.1", self.folder.path, self.folder.lastPathComponent, id, file, digest, provider, owner.session ?? "", kim.session ?? "", server.setupCode]
                + people.map(\.id.uuidString)

            // What was asked of the provider so far, and the log, stay as they are.
            let before = await fake.requests.count, events = try server.store.events().count
            owner.received = ""
            let view = try await owner.object(.get, "/api/diagnostics")
            // The answer's headers are in here too, and one of them says "same-origin".
            let received = owner.received.replacingOccurrences(of: "same-origin", with: "")
            for seed in seeds {
                XCTAssertFalse(seed.isEmpty)
                XCTAssertNil(received.range(of: seed, options: .caseInsensitive), seed)
            }
            let after = await fake.requests.count
            XCTAssertEqual(after, before)
            XCTAssertEqual(try server.store.events().count, events)

            // Only words from fixed lists and dates can appear, so a new field with free text fails here.
            let known: Set<String> = ["appleSilicon", "intel", "enough", "low", "compatible", "never", "notStarted"]
            func check(_ value: Any, _ path: String) {
                switch value {
                case let value as [String: Any]: for (name, value) in value { check(value, path + "." + name) }
                case let value as [Any]: for value in value { check(value, path) }
                case let value as String: XCTAssertTrue(known.contains(value) || (try? Date(value, strategy: .iso8601)) != nil, "\(path): \(value)")
                default: break
                }
            }
            let report = try XCTUnwrap(view["report"] as? [String: Any])
            check(report, "report")
            // The words to pass on say nothing that the page's own fields don't.
            XCTAssertEqual((view["text"] as? String)?.contains("Freshness: never"), true)
            XCTAssertEqual((report["scheduler"] as? [String: Any])?["active"] as? Int, 1)
            XCTAssertEqual((report["scheduler"] as? [String: Any])?["runs"] as? Int, 1)
            XCTAssertEqual((report["providers"] as? [[String: Any]])?.first?["daysSinceReply"] as? Int, 0)
            XCTAssertEqual((report["providers"] as? [[String: Any]])?.first?["modelsOn"] as? Int, 1)
        }
    }

    /// The build comes from the app. Anything but a number is dropped, in case it ever carries more.
    func testABuildThatIsNotANumberIsLeftOut() async throws {
        let odd = try await HomeServer(folder: folder, key: key, build: "/Users/quillfeather/build 7").diagnostics()
        XCTAssertEqual(odd.service.build, 0)
        XCTAssertFalse(odd.text.contains("quillfeather"))
        let usual = try await HomeServer(folder: folder, key: key, build: "1798000000").diagnostics()
        XCTAssertEqual(usual.service.build, 1_798_000_000)
        XCTAssertTrue(usual.text.contains("Build: 1798000000"))
    }

    func testBackupAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func freshness(_ days: Double?) -> Diagnostics.Backup.Freshness { Diagnostics.Backup(hasCode: true, last: days.map { now.addingTimeInterval(-$0 * 86_400) }, now: now).freshness }
        XCTAssertEqual([nil, 0, 7, 7.1, 30, 30.1].map(freshness), [.never, .recent, .recent, .aging, .aging, .old])
    }

    func testTheSchedulerSaysWhetherItLooks() async throws {
        try await withHome { owner, server, _, _ in
            let now = Date()
            typealias State = Diagnostics.Scheduler.State
            func state(_ look: (at: Date, failed: Bool)?) -> State { Diagnostics.Scheduler.state(look, now: now) }
            XCTAssertEqual([state(nil), state((now, false)), state((now, true)), state((now.addingTimeInterval(-61), false))], [.notStarted, .working, .failing, .stalled])

            let loop = Task { await server.runSchedules() }
            for _ in 0..<100 where server.pulse.look == nil { try await Task.sleep(for: .milliseconds(20)) }
            loop.cancel()
            await loop.value
            let working = try await server.diagnostics()
            XCTAssertEqual(working.scheduler.state, .working)

            // Due at eight and nobody looked until half past.
            try await owner.add("List.md", Data("- [ ] one\n".utf8))
            let files = try await owner.files()
            let made = try await owner.object(.post, "/api/digests", ["name": "Daily", "files": [try XCTUnwrap(files["List.md"])]])
            let digest = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
            try await owner.call(.post, "/api/digests/\(digest)/schedules", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"])
            let sam = try XCTUnwrap(try server.store.account(named: "Sam")?.account.id), due = try server.store.schedules(of: sam)[0].first
            var late = try await server.diagnostics(now: due.addingTimeInterval(30))
            XCTAssertEqual(late.scheduler.overdue, 0)
            late = try await server.diagnostics(now: due.addingTimeInterval(1_800))
            XCTAssertEqual(late.scheduler.overdue, 1)
            XCTAssertEqual(late.scheduler.state, .stalled)
            try server.store.runDue(now: due.addingTimeInterval(1_800))
            late = try await server.diagnostics(now: due.addingTimeInterval(1_800))
            XCTAssertEqual([late.scheduler.overdue, late.scheduler.runs, late.scheduler.runsWithProblem], [0, 1, 0])
        }
    }
}
