import ChatCore
import Foundation
import HTTPTypes
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// A service that a test can hold up, take offline or make refuse. It answers like the example.
private actor HeldService: ConnectorAdapter, ConnectorSignIn {
    nonisolated var connector: Connector { Connector(id: "example-playlists", name: "Example playlists", scopes: [ExamplePlaylists.tool], adapter: self, signIn: self) }
    private var failure: ConnectorFailure?
    private var holding = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var tokens: [Data] = []
    private(set) var links = 0

    func fail(_ failure: ConnectorFailure?) { self.failure = failure }
    func hold() { holding = true }
    func release() {
        holding = false
        waiting.forEach { $0.resume() }
        waiting = []
    }
    /// Until this many calls are held up.
    func untilHeld(_ count: Int = 1) async throws {
        for _ in 0..<500 where waiting.count < count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(waiting.count, count)
    }
    /// Doesn't notice that its caller has gone, like a service that answers anyway.
    private func pause() async { if holding { await withCheckedContinuation { waiting.append($0) } } }

    func isOnline() async -> Bool { failure != .offline }

    func link(for person: UUID) async throws -> (token: Data, accountLabel: String) {
        links += 1
        await pause()
        if let failure { throw failure }
        return try await ExampleSignIn().link(for: person)
    }

    func tools() async throws -> [ConnectorTool] { try await ExamplePlaylists().tools() }

    func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] {
        tokens.append(token)
        await pause()
        if let failure { throw failure }
        return try await ExamplePlaylists().read(tool, token: token)
    }
}

/// Personal connections, with a made-up service and a stand-in for the Keychain.
final class ConnectionTests: HomeTestCase {
    private let path = "/api/connections/example-playlists", admin = "/api/admin/connections/example-playlists"
    private let secrets = MadeUpSecrets()
    private let service = HeldService()

    private func make() throws -> HomeServer { try HomeServer(folder: folder, key: key, secrets: secrets, connectors: [service.connector]) }

    /// With an owner, who has turned the connector on, and Kim and Alex, who have joined.
    private func withPeople(_ body: @escaping (HomeServer, _ owner: Browser, _ kim: Browser, _ alex: Browser) async throws -> Void) async throws {
        let server = try make()
        try await server.application().test(.router) { client in
            let owner = Browser(client), kim = Browser(client), alex = Browser(client)
            try await self.setUp(owner, server)
            try await kim.join(try await owner.invite("Kim"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await owner.call(.put, self.admin, ["enabled": true])
            try await body(server, owner, kim, alex)
        }
        await service.release()
    }

    private func only(_ view: Any?) throws -> [String: Any] {
        let list = try XCTUnwrap((view as? [String: Any])?["connections"] as? [[String: Any]])
        XCTAssertEqual(list.count, 1)
        return try XCTUnwrap(list.first)
    }

    private func isLinked(_ browser: Browser) async throws -> Bool { try only(try await browser.call(.get, "/api/connections"))["linked"] as? Bool ?? false }

    private func connect(_ browser: Browser) async throws { try await browser.call(.post, path + "/link", ["consent": true]) }

    private func id(_ name: String, _ server: HomeServer) throws -> UUID { try XCTUnwrap(try server.store.account(named: name)).account.id }

    /// Answers with the status, for a request that runs beside others.
    private func start(_ method: HTTPRequest.Method, _ path: String, _ browser: Browser, _ body: String? = nil) -> Task<(Int, String), any Error> {
        let client = browser.client, session = browser.session ?? ""
        return Task {
            try await client.execute(uri: path, method: method, headers: [.authorization: "Bearer " + session, .origin: "http://localhost", .contentType: "application/json"],
                                     body: body.map { .init(string: $0) }) { (Int($0.status.code), String(buffer: $0.body)) }
        }
    }

    // MARK: The contract

    func testTheAnswersMatchTheSharedExamples() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Browser/connections.json").standardizedFileURL
        let examples = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
        let requests = try XCTUnwrap(examples["requests"] as? [String: [String: Any]])
        func check(_ answer: Any?, _ name: String, line: UInt = #line) throws {
            var answer = try XCTUnwrap(answer as? [String: Any]), connection = try only(answer)
            // Only the made-up account's number differs from run to run.
            if let label = connection["accountLabel"] as? String {
                XCTAssertNotNil(label.range(of: "^Example account [0-9A-F]{6}$", options: .regularExpression), label, line: line)
                connection["accountLabel"] = "Example account A1B2C3"
            }
            answer["connections"] = [connection]
            XCTAssertEqual(answer as NSDictionary, try XCTUnwrap(examples[name] as? NSDictionary), name, line: line)
        }
        let server = try make()
        try await server.application().test(.router) { client in
            let owner = Browser(client), kim = Browser(client)
            try await self.setUp(owner, server)
            try await kim.join(try await owner.invite("Kim"))
            try check(try await owner.call(.get, "/api/connections"), "ownerAtFirst")
            try check(try await owner.call(.put, self.admin, requests["turnOn"]), "ownerTurnedOn")
            try check(try await kim.call(.get, "/api/connections"), "memberBeforeLinking")
            try check(try await kim.call(.post, self.path + "/link", requests["link"]), "memberLinked")
            await self.service.fail(.offline)
            try check(try await kim.call(.get, "/api/connections"), "memberLinkedOffline")
            await self.service.fail(nil)
            try await owner.call(.put, self.admin, requests["turnOff"])
            try check(try await kim.call(.get, "/api/connections"), "memberLinkedTurnedOff")
            try await owner.call(.put, self.admin, requests["turnOn"])
            try check(try await kim.call(.delete, self.path + "/link"), "memberBeforeLinking")
        }
    }

    func testEverythingStartsOffAndOnlyTheOwnerChangesThat() async throws {
        try await withPeople { server, owner, kim, alex in
            // An admin is not enough.
            for person in [alex, kim] {
                try await person.call(.put, self.admin, ["enabled": false], expect: 403)
                let view = try await person.object(.get, "/api/connections")
                XCTAssertEqual(view["canManage"] as? Bool, false)
            }
            // Doing it twice is noted once.
            try await owner.call(.put, self.admin, ["enabled": true])
            try await owner.call(.put, self.admin, ["enabled": false])
            try await kim.call(.post, self.path + "/link", ["consent": true], expect: 409)
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 409)
            XCTAssertEqual(try server.store.events().filter { [.connectionOn, .connectionOff].contains($0.kind) }.map(\.kind), [.connectionOff, .connectionOn])
            let links = await self.service.links
            XCTAssertEqual(links, 0)
            for (method, path) in [(HTTPRequest.Method.put, "/api/admin/connections/other"), (.delete, "/api/connections/other/link")] {
                try await owner.call(method, path, method == .put ? ["enabled": true] : nil, expect: 404)
            }
        }
    }

    func testNothingIsConnectedWithoutAgreeing() async throws {
        try await withPeople { _, _, kim, _ in
            for form in [[:], ["consent": false], ["consent": "yes"]] as [[String: Any]] { try await kim.call(.post, self.path + "/link", form, expect: 400) }
            let linked = try await self.isLinked(kim), links = await self.service.links
            XCTAssertFalse(linked)
            XCTAssertEqual(links, 0)
            XCTAssertEqual(self.secrets.all.count, 0)
        }
    }

    // MARK: Two people

    func testEachPersonHasTheirOwnAccount() async throws {
        try await withPeople { server, owner, kim, alex in
            // Naming someone else in the request changes nothing.
            let sam = try self.id("Sam", server)
            try await kim.call(.post, self.path + "/link", ["consent": true, "person": sam.uuidString, "account": sam.uuidString])
            let others = try await self.isLinked(owner), linked = try await self.isLinked(alex)
            XCTAssertFalse(others || linked)
            try await owner.call(.get, self.path + "/tools/playlists.read", expect: 409)
            try await self.connect(alex)
            let kims = try await kim.object(.get, self.path + "/tools/playlists.read"), alexs = try await alex.object(.get, self.path + "/tools/playlists.read")
            let label = try XCTUnwrap(kims["accountLabel"] as? String), other = try XCTUnwrap(alexs["accountLabel"] as? String)
            XCTAssertNotEqual(label, other)
            XCTAssertEqual(kims["current"] as? Bool, true)
            let number = try XCTUnwrap(label.split(separator: " ").last), otherNumber = try XCTUnwrap(other.split(separator: " ").last)
            XCTAssertTrue(kim.received.contains("Morning songs of \(number)") && alex.received.contains("Morning songs of \(otherNumber)"))
            // One ends theirs, and the other goes on.
            try await alex.call(.delete, self.path + "/link")
            try await alex.call(.get, self.path + "/tools/playlists.read", expect: 409)
            try await kim.call(.get, self.path + "/tools/playlists.read")
            for list in ["people", "usage", "activity"] { try await owner.call(.get, "/api/admin/" + list) }
            try await owner.call(.get, "/api/diagnostics")
            XCTAssertFalse(owner.received.contains(number) || alex.received.contains(number) || kim.received.contains(otherNumber))
            XCTAssertFalse(owner.received.contains("linked\":true"), "the owner can't see who is connected")
        }
    }

    func testAChildHasNoConnections() async throws {
        let server = try HomeServer(folder: folder, key: key, features: [.children], secrets: secrets, connectors: [service.connector])
        try await server.application().test(.router) { client in
            let owner = Browser(client), robin = Browser(client), kim = Browser(client)
            try await self.setUp(owner, server)
            try await owner.call(.put, self.admin, ["enabled": true])
            try await robin.join(try await owner.invite("Robin", role: "child"))
            try await robin.call(.get, "/api/connections", expect: 403)
            try await robin.call(.post, self.path + "/link", ["consent": true], expect: 403)
            try await robin.call(.get, self.path + "/tools/playlists.read", expect: 403)
            // Someone who becomes a child loses theirs, and doesn't get it back as an adult.
            try await kim.join(try await owner.invite("Kim"))
            try await self.connect(kim)
            let person = "/api/admin/people/\(try self.id("Kim", server))"
            try await owner.call(.patch, person, ["role": "child"])
            XCTAssertEqual(self.secrets.all.count, 0)
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 403)
            try await owner.call(.patch, person, ["role": "member"])
            let linked = try await self.isLinked(kim)
            XCTAssertFalse(linked)
        }
    }

    // MARK: Secrets

    func testTheTokenStaysInTheKeychain() async throws {
        try await withPeople { server, owner, kim, _ in
            try await self.connect(kim)
            try await kim.call(.get, self.path + "/tools/playlists.read")
            XCTAssertEqual(self.secrets.all.count, 1)
            let token = String(decoding: try XCTUnwrap(self.secrets.all.values.first), as: UTF8.self)
            let used = await self.service.tokens
            XCTAssertEqual(used.map { String(decoding: $0, as: UTF8.self) }, [token])
            XCTAssertFalse(try XCTUnwrap(self.secrets.all.keys.first).contains(try self.id("Kim", server).uuidString.lowercased()))
            try await owner.call(.get, "/api/admin/activity")
            try await owner.call(.get, "/api/diagnostics")
            XCTAssertFalse((kim.received + owner.received).contains(token))
            // Nor in the files, even to someone who can open them.
            try server.connections.dump().forEach { XCTAssertFalse($0.contains(token), $0) }
            for name in try FileManager.default.contentsOfDirectory(atPath: self.folder.path) {
                let bytes = (try? Data(contentsOf: self.folder.appendingPathComponent(name))) ?? Data()
                XCTAssertNil(bytes.range(of: Data(token.utf8)), name)
            }
            XCTAssertNil(HomeStore.purpose(ofFile: Connections.file), "a backup must not carry connections")
        }
    }

    func testWithoutAKeychainNobodyConnects() async throws {
        let server = try HomeServer(folder: folder, key: key)
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            try await self.setUp(owner, server)
            try await owner.call(.put, self.admin, ["enabled": true])
            try await owner.call(.post, self.path + "/link", ["consent": true], expect: 409)
        }
    }

    func testAKeychainThatRefusesLeavesNothingHalfDone() async throws {
        try await withPeople { _, _, kim, _ in
            self.secrets.isLocked = true
            try await kim.call(.post, self.path + "/link", ["consent": true], expect: 500)
            let linked = try await self.isLinked(kim)
            XCTAssertFalse(linked)
            self.secrets.isLocked = false
            try await self.connect(kim)
            // Ending it works at once, and the token goes at the next start.
            self.secrets.isLocked = true
            try await kim.call(.delete, self.path + "/link")
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 409)
            self.secrets.isLocked = false
            XCTAssertEqual(self.secrets.all.count, 1)
        }
        _ = try make()
        XCTAssertEqual(secrets.all.count, 0)
    }

    // MARK: Connecting again, restarts and refusals

    func testConnectingAgainReplacesTheToken() async throws {
        try await withPeople { _, _, kim, _ in
            try await self.connect(kim)
            let first = self.secrets.all
            try await self.connect(kim)
            XCTAssertEqual(self.secrets.all.count, 1)
            XCTAssertNotEqual(self.secrets.all, first)
            try await kim.call(.get, self.path + "/tools/playlists.read")
            let used = await self.service.tokens
            XCTAssertEqual(used, Array(self.secrets.all.values))
        }
    }

    func testALinkSurvivesARestart() async throws {
        var session: String?
        try await withPeople { _, _, kim, _ in
            try await self.connect(kim)
            session = kim.session
        }
        // What an interrupted attempt leaves behind: a token whose link never counted.
        let again = try make()
        try secrets.save(Data("stray".utf8), for: "stray")
        try again.connections.leavePending("stray", person: try id("Kim", again))
        let server = try make()
        XCTAssertEqual(secrets.all.count, 1)
        try await server.application().test(.router) { client in
            let kim = Browser(client)
            kim.session = session
            let linked = try await self.isLinked(kim)
            XCTAssertTrue(linked)
            try await kim.call(.get, self.path + "/tools/playlists.read")
        }
    }

    func testAnAccessThatEndedJustBeforeACrashEndsTheLinkAtTheNextStart() async throws {
        try await withPeople { server, _, kim, _ in
            try await self.connect(kim)
            try server.store.setAccess(false, of: try self.id("Kim", server), by: try self.id("Sam", server))
        }
        let server = try make()
        try server.store.setAccess(true, of: try id("Kim", server), by: try id("Sam", server))
        let linked = try await server.connections.list(for: try id("Kim", server)).contains(where: \.linked)
        XCTAssertFalse(linked)
        XCTAssertEqual(secrets.all.count, 0)
    }

    func testANewHomeInheritsNoConnections() async throws {
        try await withPeople { _, _, kim, _ in try await self.connect(kim) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(HomeStore.file))
        let fresh = try make()
        XCTAssertEqual(secrets.all.count, 0)
        let view = try await fresh.connections.list(for: UUID())
        XCTAssertEqual(view.map(\.enabled), [false])
    }

    func testAServiceThatRefusesEndsTheLink() async throws {
        try await withPeople { _, _, kim, _ in
            try await self.connect(kim)
            try await kim.call(.get, self.path + "/tools/playlists.read")
            await self.service.fail(.revoked)
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 409)
            await self.service.fail(nil)
            let linked = try await self.isLinked(kim)
            XCTAssertFalse(linked)
            XCTAssertEqual(self.secrets.all.count, 0)
            try await self.connect(kim)
            try await kim.call(.get, self.path + "/tools/playlists.read")
        }
    }

    func testWithoutAConnectionOnlyWhatThePersonReadBeforeIsShown() async throws {
        try await withPeople { _, owner, kim, alex in
            try await self.connect(kim)
            try await self.connect(alex)
            let before = try await kim.object(.get, self.path + "/tools/playlists.read")
            await self.service.fail(.offline)
            let now = try await kim.object(.get, self.path + "/tools/playlists.read")
            XCTAssertEqual(now["current"] as? Bool, false)
            XCTAssertEqual(now["entries"] as? NSArray, before["entries"] as? NSArray)
            try await alex.call(.get, self.path + "/tools/playlists.read", expect: 409)
            // Turning it off forgets what was read, for good.
            try await owner.call(.put, self.admin, ["enabled": false])
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 409)
            try await owner.call(.put, self.admin, ["enabled": true])
            try await kim.call(.get, self.path + "/tools/playlists.read", expect: 409)
            let linked = try await self.isLinked(kim)
            XCTAssertTrue(linked)
        }
    }

    // MARK: Changes while the service is answering

    func testNothingArrivesAfterALinkEnds() async throws {
        try await withPeople { server, owner, kim, _ in
            let person = "/api/admin/people/\(try self.id("Kim", server))"
            let ends: [(String, () async throws -> Void, Int)] = [
                ("disconnected", { try await kim.call(.delete, self.path + "/link") }, 409),
                ("turned off and on", {
                    try await owner.call(.put, self.admin, ["enabled": false])
                    try await owner.call(.put, self.admin, ["enabled": true])
                }, 409),
                ("signed out", { try await kim.call(.delete, "/api/session", expect: 204) }, 401),
                ("access off", {
                    try await owner.call(.patch, person, ["access": false])
                }, 409)
            ]
            for (name, end, status) in ends {
                if kim.session == nil { try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"]) }
                try await self.connect(kim)
                await self.service.hold()
                let read = self.start(.get, self.path + "/tools/playlists.read", kim)
                try await self.service.untilHeld()
                try await end()
                await self.service.release()
                let answer = try await read.value
                XCTAssertEqual(answer.0, status, "\(name): \(answer.1)")
                XCTAssertFalse(answer.1.contains("Morning songs"), name)
                if name == "signed out" { kim.session = nil }
            }
            XCTAssertEqual(self.secrets.all.count, 0)
        }
    }

    func testAReadWithAReplacedTokenIsNotShown() async throws {
        try await withPeople { _, _, kim, _ in
            try await self.connect(kim)
            await self.service.hold()
            let read = self.start(.get, self.path + "/tools/playlists.read", kim)
            try await self.service.untilHeld()
            // Connecting is held up as well, so it is let go together with the read.
            let again = self.start(.post, self.path + "/link", kim, #"{"consent":true}"#)
            try await self.service.untilHeld(2)
            await self.service.release()
            let (linked, answer) = (try await again.value.0, try await read.value.0)
            XCTAssertEqual(linked, 200)
            // Whichever came first, the saved link is the new one and its token the only one.
            XCTAssertTrue([200, 409].contains(answer))
            XCTAssertEqual(self.secrets.all.count, 1)
        }
    }

    func testAnAttemptThatIsOvertakenLeavesNothing() async throws {
        try await withPeople { server, owner, kim, _ in
            let person = "/api/admin/people/\(try self.id("Kim", server))"
            let ends: [(String, () async throws -> Void, Int)] = [
                ("disconnected", { try await kim.call(.delete, self.path + "/link") }, 409),
                ("turned off and on", {
                    try await owner.call(.put, self.admin, ["enabled": false])
                    try await owner.call(.put, self.admin, ["enabled": true])
                }, 409),
                ("access off", { try await owner.call(.patch, person, ["access": false]) }, 401)
            ]
            for (name, end, status) in ends {
                await self.service.hold()
                let attempt = self.start(.post, self.path + "/link", kim, #"{"consent":true}"#)
                try await self.service.untilHeld()
                try await end()
                await self.service.release()
                let answer = try await attempt.value
                XCTAssertEqual(answer.0, status, "\(name): \(answer.1)")
                XCTAssertEqual(self.secrets.all.count, 0, name)
            }
            let linked = try await server.connections.list(for: try self.id("Kim", server)).contains(where: \.linked)
            XCTAssertFalse(linked)
        }
    }

    func testAnAdminWhoBecomesAMemberKeepsOnlyTheirOwnLink() async throws {
        try await withPeople { server, owner, _, alex in
            try await self.connect(alex)
            try await owner.call(.patch, "/api/admin/people/\(try self.id("Alex", server))", ["role": "member"])
            try await alex.call(.get, self.path + "/tools/playlists.read")
            try await alex.call(.put, self.admin, ["enabled": false], expect: 403)
        }
    }
}

private extension Connections {
    /// Everything the file says, as text.
    func dump() throws -> [String] {
        try db.locked { try db.rows("SELECT reference || person || state || label || content FROM link") { $0.text(0) } }
    }

    func leavePending(_ reference: String, person: UUID) throws {
        try db.locked {
            try db.execute("INSERT INTO link(reference, connector, person, state) VALUES (?, 'example-playlists', ?, 'pending')", [.text(reference), .text(person.uuidString)])
        }
    }
}
