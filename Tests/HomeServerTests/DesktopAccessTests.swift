import Foundation
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// Asking this Mac for the key to localGPT.app's data. A closure stands for macOS, and every sample is invented.
final class DesktopAccessTests: HomeTestCase {
    private let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let sam = UUID(), alex = UUID()

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: app)
        try super.tearDownWithError()
    }

    /// macOS's question, which stays open until it is answered.
    private final class Mac: @unchecked Sendable {
        private let lock = NSLock(), answers = DispatchSemaphore(value: 0)
        private var asked = 0, next: Result<Data?, DesktopAccess.Refusal> = .success(nil)

        var questions: Int { lock.withLock { asked } }

        func read() throws -> Data? {
            lock.withLock { asked += 1 }
            answers.wait()
            return try lock.withLock { next }.get()
        }

        func answer(_ result: Result<Data?, DesktopAccess.Refusal>) {
            lock.withLock { next = result }
            answers.signal()
        }
    }

    private func settled(_ access: DesktopAccess, _ person: UUID) async throws -> DesktopAccess.Status {
        for _ in 0..<500 where access.status(for: person).step == .asking { try await Task.sleep(for: .milliseconds(10)) }
        return access.status(for: person)
    }

    func testMacOSIsAskedOnceAndOnlyWhenTheOwnerWantsToLook() async throws {
        let mac = Mac(), access = DesktopAccess(folder: app) { try mac.read() }
        XCTAssertEqual(access.status(for: sam), .init(available: false, step: .closed, problem: nil), "there is no localGPT.app data")
        XCTAssertThrowsError(try access.source(for: sam)) { XCTAssertEqual(($0 as? HomeError)?.status, 404) }
        try DesktopSample.write(to: app)
        XCTAssertEqual(access.status(for: sam), .init(available: true, step: .closed, problem: nil))
        XCTAssertThrowsError(try access.source(for: sam)) { XCTAssertEqual(($0 as? HomeError)?.status, 409) }
        XCTAssertEqual(mac.questions, 0)

        for _ in 0..<3 { access.ask(for: sam) }
        XCTAssertEqual(access.status(for: sam).step, .asking)
        XCTAssertThrowsError(try access.source(for: sam))
        access.ask(for: alex)
        XCTAssertEqual(access.status(for: alex).step, .closed)
        mac.answer(.success(DesktopSample.key))
        let open = try await settled(access, sam)
        XCTAssertEqual(open.step, .open)
        XCTAssertEqual(try access.source(for: sam).key, DesktopSample.key)
        access.ask(for: sam)
        XCTAssertEqual(mac.questions, 1)
    }

    func testARefusalSaysWhyAndCanBeTriedAgain() async throws {
        try DesktopSample.write(to: app)
        let mac = Mac(), access = DesktopAccess(folder: app) { try mac.read() }
        for (answer, problem) in [(.failure(.refused), "refused"), (.failure(.unavailable), "unavailable"), (.success(nil), "missing")] as [(Result<Data?, DesktopAccess.Refusal>, String)] {
            access.ask(for: sam)
            XCTAssertNil(access.status(for: sam).problem)
            mac.answer(answer)
            let status = try await settled(access, sam)
            XCTAssertEqual(status, .init(available: true, step: .closed, problem: problem))
            XCTAssertThrowsError(try access.source(for: sam))
        }
        access.ask(for: sam)
        mac.answer(.success(DesktopSample.key))
        let status = try await settled(access, sam)
        XCTAssertEqual(status, .init(available: true, step: .open, problem: nil))
    }

    func testThePermissionEndsAndIsForOnePerson() async throws {
        try DesktopSample.write(to: app)
        let mac = Mac(), access = DesktopAccess(folder: app) { try mac.read() }
        func agree(_ person: UUID) async throws {
            access.ask(for: person)
            mac.answer(.success(DesktopSample.key))
            let status = try await settled(access, person)
            XCTAssertEqual(status.step, .open)
        }
        try await agree(sam)
        // Each use makes it last longer.
        let start = Date()
        _ = try access.source(for: sam, now: start.addingTimeInterval(1500))
        _ = try access.source(for: sam, now: start.addingTimeInterval(3000))
        XCTAssertThrowsError(try access.source(for: sam, now: start.addingTimeInterval(3000 + DesktopAccess.patience + 1)))
        XCTAssertEqual(access.status(for: sam, now: start.addingTimeInterval(3000)).step, .closed, "it doesn't come back")

        try await agree(sam)
        // Someone else's look neither gets the key nor ends the permission.
        XCTAssertThrowsError(try access.source(for: alex))
        XCTAssertEqual(access.status(for: alex).step, .closed)
        XCTAssertNoThrow(try access.source(for: sam))
        // When someone else became the owner and asked, the earlier one's is over.
        try await agree(alex)
        XCTAssertThrowsError(try access.source(for: sam))
        XCTAssertEqual(mac.questions, 3)
    }

    func testNothingIsReadBeforePermissionAndAWrongKeyIsForgotten() async throws {
        try DesktopSample.write(to: app)
        let server = try HomeServer(folder: folder, key: key, desktop: DesktopAccess(folder: app) { Data(repeating: 9, count: 32) })
        try await server.application().test(.router) { client in
            let owner = Browser(client), admin = Browser(client)
            try await self.setUp(owner, server)
            try await admin.join(try await owner.invite("Alex", role: "admin"))
            try await admin.call(.post, "/api/migration/open", [:], expect: 403)
            for path in ["preview", "contents", "import"] { try await owner.call(.post, "/api/migration/" + path, [:], expect: 409) }
            try await self.openDesktop(owner)
            let state = try await owner.object(.get, "/api/migration")
            XCTAssertEqual(Set(state.keys), ["available", "step"], "no key and no path")
            try await owner.call(.post, "/api/migration/preview", [:], expect: 400)
            try await owner.call(.post, "/api/migration/preview", [:], expect: 409)
        }
    }

    func testStageReadsButLeavesTheSchedulesAlone() async throws {
        try DesktopSample.write(to: app)
        func files() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: FileManager.default.subpathsOfDirectory(atPath: app.path).map { ($0, (try? Data(contentsOf: app.appendingPathComponent($0))) ?? Data()) })
        }
        let before = try files()
        let server = try HomeServer(folder: folder, key: key, desktop: DesktopAccess(folder: app) { DesktopSample.key }, edition: HomeEdition(bundle: HomeEdition.stageBundle))
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            try await self.setUp(owner, server)
            try await self.openDesktop(owner)
            try await owner.call(.post, "/api/migration/import", [:])
            let chats = try await owner.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 4)
            func schedule() async throws -> [String: Any] {
                let view = try await owner.object(.get, "/api/digests")
                return try XCTUnwrap((view["schedules"] as? [[String: Any]])?.first)
            }
            let found = try await schedule(), id = try XCTUnwrap(found["id"] as? String)
            XCTAssertEqual(try files(), before)
            // As if the owner had stopped it there, when Home could take it over.
            let digests = self.app.appendingPathComponent("Digests"), ticket = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: digests.path).first)
            for name in ["control", "stopped"] { try Data().write(to: digests.appendingPathComponent(ticket + "/" + name)) }
            let stopped = try files()
            try await owner.call(.post, "/api/migration/schedules/\(id)", [:], expect: 409)
            let after = try await schedule()
            XCTAssertEqual(after["awaitsHandoff"] as? Bool, true)
            XCTAssertEqual(try files(), stopped)
        }
    }
}
