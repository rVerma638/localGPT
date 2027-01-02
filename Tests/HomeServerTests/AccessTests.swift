import ChatCore
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOEmbedded
import XCTest
@testable import HomeServer

/// Checks every address of the server, so a new one can't miss the rules by accident.
final class AccessTests: HomeTestCase {
    enum Level { case anyone, signedIn, admin, owner }

    struct Route {
        let level: Level
        let method: HTTPRequest.Method
        let path: String
        /// A complete form, so a refusal is about the person and not about a missing field.
        var form: [String: Any] = [:]

        init(_ level: Level, _ method: HTTPRequest.Method, _ path: String, _ form: [String: Any] = [:]) {
            (self.level, self.method, self.path, self.form) = (level, method, path, form)
        }

        var name: String { "\(method.rawValue) \(path)" }
        func path(_ id: String) -> String {
            path.replacingOccurrences(of: ":tool", with: "playlists.read").replacingOccurrences(of: ":id", with: id).replacingOccurrences(of: ":run", with: id).replacingOccurrences(of: ":member", with: id).replacingOccurrences(of: ":collection", with: id).replacingOccurrences(of: ":page", with: "1").replacingOccurrences(of: ":question", with: id).replacingOccurrences(of: ":chat", with: id).replacingOccurrences(of: ":share", with: id).replacingOccurrences(of: ":check", with: id)
        }
    }

    static let some = UUID().uuidString

    /// Add each new address here with who may use it. `testEveryAddressIsListed` fails until it is.
    static let routes: [Route] = [
        Route(.anyone, .get, "/api/state"), Route(.anyone, .get, "/api/presence/:challenge"), Route(.anyone, .post, "/api/setup"),
        Route(.anyone, .post, "/api/session"), Route(.anyone, .delete, "/api/session"), Route(.anyone, .post, "/api/join"),
        Route(.anyone, .post, "/api/join/check"), Route(.anyone, .post, "/api/restore"),
        Route(.anyone, .post, "/api/devices"),

        Route(.signedIn, .post, "/api/password", ["current": "not this one", "new": "another password"]),
        Route(.signedIn, .delete, "/api/sessions/others"), Route(.signedIn, .get, "/api/usage"),
        Route(.signedIn, .get, "/api/models"), Route(.signedIn, .get, "/api/chats"), Route(.signedIn, .get, "/api/chats/:id"),
        Route(.signedIn, .patch, "/api/chats/:id", ["title": "Changed", "pinned": true]), Route(.signedIn, .post, "/api/chats/search", ["text": "wombat"]),
        Route(.owner, .get, "/api/migration"), Route(.owner, .post, "/api/migration/preview", [:]),
        Route(.owner, .post, "/api/migration/schedules/:id", [:]), Route(.owner, .post, "/api/migration/contents", [:]), Route(.owner, .post, "/api/migration/import", [:]),
        Route(.signedIn, .put, "/api/folders", ["from": "Trips", "to": "Travel"]),
        Route(.signedIn, .get, "/api/notices"), Route(.signedIn, .post, "/api/notices/opened", ["results": [["kind": "digest", "id": 1]]]),
        Route(.signedIn, .get, "/api/templates"), Route(.signedIn, .post, "/api/templates", ["name": "Added", "text": "Added"]),
        Route(.signedIn, .put, "/api/templates/:id", ["name": "Changed", "text": "Changed"]), Route(.signedIn, .delete, "/api/templates/:id"),
        Route(.signedIn, .get, "/api/requests"), Route(.signedIn, .get, "/api/requests/:id"),
        Route(.signedIn, .post, "/api/requests", ["submission": "access-test-1", "title": "Kitchen tap dripping again"]),
        Route(.signedIn, .patch, "/api/requests/:id", ["version": 1, "nextStep": "Changed"]),
        Route(.signedIn, .post, "/api/requests/:id/steps", ["version": 1, "step": "cancel"]), Route(.signedIn, .delete, "/api/requests/:id"),
        Route(.signedIn, .get, "/api/requests/people"), Route(.signedIn, .post, "/api/requests/:id/share", ["to": UUID().uuidString, "fields": ["title"]]),
        Route(.signedIn, .post, "/api/requests/:id/shares", ["to": UUID().uuidString, "fields": ["title"], "fingerprint": "none"]),
        Route(.signedIn, .delete, "/api/requests/:id/shares/:share"), Route(.signedIn, .get, "/api/shared"),
        Route(.signedIn, .post, "/api/shared/:id/answer", ["accept": true]), Route(.signedIn, .post, "/api/shared/:id/fix", ["text": "Fixed it"]),
        Route(.signedIn, .post, "/api/requests/:id/check", ["records": [UUID().uuidString]]),
        Route(.signedIn, .post, "/api/requests/:id/checks", ["records": [UUID().uuidString], "deadline": "2030-01-01T00:00:00Z", "fingerprint": "none"]),
        Route(.signedIn, .get, "/api/requests/:id/checks"), Route(.signedIn, .delete, "/api/requests/:id/checks/:check"),
        Route(.signedIn, .put, "/api/models/preferred", ["provider": some, "model": "small"]),
        Route(.signedIn, .delete, "/api/chats/:id"), Route(.signedIn, .post, "/api/chats/:id/stop"), Route(.signedIn, .get, "/api/chats/:id/reply"),
        Route(.signedIn, .post, "/api/messages", ["provider": some, "model": "small", "text": "Hi"]),
        Route(.signedIn, .post, "/api/chat-files"), Route(.signedIn, .delete, "/api/chat-files/:id"),
        Route(.signedIn, .get, "/api/files"), Route(.signedIn, .post, "/api/files"), Route(.signedIn, .post, "/api/files/search", ["text": "heron"]),
        Route(.signedIn, .get, "/api/files/:id"), Route(.signedIn, .get, "/api/files/:id/original"), Route(.signedIn, .get, "/api/files/:id/pages/:page"),
        Route(.signedIn, .delete, "/api/files/:id"), Route(.signedIn, .post, "/api/facts", ["title": "Added", "text": "Added"]),
        Route(.signedIn, .put, "/api/facts/:id", ["title": "Changed", "text": "Changed"]),
        Route(.signedIn, .get, "/api/digests"), Route(.signedIn, .post, "/api/digests", ["name": "Added", "files": [some]]),
        Route(.signedIn, .put, "/api/digests/:id", ["name": "Changed", "files": [some]]), Route(.signedIn, .delete, "/api/digests/:id"), Route(.signedIn, .post, "/api/digests/:id/run"),
        Route(.signedIn, .post, "/api/digests/:id/schedules", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"]),
        Route(.signedIn, .patch, "/api/schedules/:id", ["active": false]), Route(.signedIn, .delete, "/api/schedules/:id"),
        Route(.signedIn, .delete, "/api/runs/:run"), Route(.signedIn, .post, "/api/devices/code"),
        Route(.signedIn, .get, "/api/devices"), Route(.signedIn, .delete, "/api/devices/:id"),
        Route(.signedIn, .get, "/api/features"), Route(.admin, .put, "/api/admin/features", ["questions": false]),
        Route(.signedIn, .get, "/api/tasks"),
        Route(.signedIn, .post, "/api/tasks", ["name": "Added", "prompt": "Hi", "provider": some, "model": "small", "when": ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"], "limit": ["tokens": 5]]),
        Route(.signedIn, .post, "/api/tasks/preview", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"]),
        Route(.signedIn, .post, "/api/tasks/:id/approval", ["scope": "made up", "days": 30]), Route(.signedIn, .delete, "/api/tasks/:id/approval"),
        Route(.signedIn, .patch, "/api/tasks/:id", ["active": false]), Route(.signedIn, .delete, "/api/tasks/:id"),
        Route(.signedIn, .get, "/api/demo"), Route(.signedIn, .get, "/api/rules"), Route(.signedIn, .post, "/api/rules/more-time"),
        Route(.signedIn, .post, "/api/task-runs/:id/cancel"), Route(.signedIn, .post, "/api/task-runs/:id/retry", ["acceptRepeat": true]),
        Route(.signedIn, .get, "/api/memory"), Route(.signedIn, .put, "/api/memory", ["on": true]),
        Route(.signedIn, .put, "/api/memory/facts/:id", ["remember": true, "fingerprint": "made up"]),
        Route(.signedIn, .get, "/api/projects"), Route(.signedIn, .post, "/api/projects", ["name": "Added"]),
        Route(.signedIn, .patch, "/api/projects/:id", ["name": "Changed"]), Route(.signedIn, .delete, "/api/projects/:id"),
        Route(.signedIn, .put, "/api/projects/:id/settings", ["instructions": "Changed"]),
        Route(.signedIn, .post, "/api/projects/:id/collections", ["name": "Added"]),
        Route(.signedIn, .patch, "/api/projects/:id/collections/:collection", ["name": "Changed"]), Route(.signedIn, .delete, "/api/projects/:id/collections/:collection"),
        Route(.signedIn, .post, "/api/projects/:id/members", ["name": "Kim"]),
        Route(.signedIn, .put, "/api/projects/:id/members/:member", ["manager": false]), Route(.signedIn, .delete, "/api/projects/:id/members/:member"),

        Route(.admin, .get, "/api/admin/people"), Route(.admin, .post, "/api/admin/people", ["name": "Pat", "role": "member"]),
        Route(.admin, .patch, "/api/admin/people/:id", ["access": false]), Route(.admin, .post, "/api/admin/people/:id/link"),
        Route(.admin, .delete, "/api/admin/people/:id"), Route(.admin, .put, "/api/admin/people/:id/limit", ["tokens": 5]),
        Route(.admin, .get, "/api/admin/people/:id/rules"), Route(.admin, .patch, "/api/admin/people/:id/rules", ["deletesChats": true]),
        Route(.admin, .get, "/api/admin/children/guide"), Route(.admin, .put, "/api/admin/children/guide", ["text": "x", "fingerprint": "x"]),
        Route(.admin, .get, "/api/admin/people/:id/chats"), Route(.admin, .get, "/api/admin/people/:id/chats/:chat"),
        Route(.admin, .get, "/api/admin/people/:id/questions"), Route(.admin, .put, "/api/admin/people/:id/questions/:question", ["decision": "keep"]),
        Route(.admin, .get, "/api/admin/children"), Route(.admin, .put, "/api/admin/people/:id/more-time", ["minutes": 30]),
        Route(.admin, .get, "/api/admin/usage"), Route(.admin, .get, "/api/admin/activity"), Route(.admin, .get, "/api/admin/providers"),
        Route(.admin, .post, "/api/admin/providers", ["name": "New", "kind": "compatible", "address": "http://127.0.0.1:9/v1", "key": "synthetic-key-0000"]),
        Route(.admin, .patch, "/api/admin/providers/:id", ["name": "Renamed"]), Route(.admin, .delete, "/api/admin/providers/:id"),
        Route(.admin, .post, "/api/admin/providers/:id/refresh"), Route(.admin, .post, "/api/admin/providers/:id/test", ["model": "small"]),
        Route(.admin, .put, "/api/admin/providers/:id/models", ["model": "large", "enabled": true]),
        Route(.admin, .put, "/api/admin/providers/:id/children", ["fingerprint": "made up"]), Route(.admin, .delete, "/api/admin/providers/:id/children"),
        Route(.admin, .get, "/api/admin/rates"),
        Route(.admin, .put, "/api/admin/providers/:id/rates", ["model": "small", "rate": ["currency": "USD", "input": "1", "output": "2", "source": "made up"]]),
        Route(.admin, .get, "/api/admin/instructions"), Route(.admin, .put, "/api/admin/instructions", ["text": "Changed"]),
        Route(.signedIn, .get, "/api/photos/:id"), Route(.signedIn, .get, "/api/voice"), Route(.signedIn, .post, "/api/voice/text"), Route(.admin, .post, "/api/admin/voice", ["language": "en-US"]),
        Route(.admin, .post, "/api/recovery/use", ["code": "00000-00000-00000-00000-00000"]),

        Route(.signedIn, .get, "/api/connections"), Route(.signedIn, .post, "/api/connections/:id/link", ["consent": true]),
        Route(.signedIn, .delete, "/api/connections/:id/link"), Route(.signedIn, .get, "/api/connections/:id/tools/:tool"),
        Route(.owner, .put, "/api/admin/connections/:id", ["enabled": true]), Route(.owner, .get, "/api/admin/connections"),
        Route(.owner, .post, "/api/admin/connections/check", ["kind": "mcp", "address": "https://service.example"]), Route(.owner, .delete, "/api/admin/connections/:id"),
        Route(.owner, .post, "/api/admin/connections", ["name": "New", "kind": "mcp", "address": "https://service.example", "tools": ["list"]]),
        Route(.owner, .get, "/api/admin/access"), Route(.owner, .put, "/api/admin/access", ["on": false]),
        Route(.owner, .get, "/api/recovery"), Route(.owner, .post, "/api/recovery", ["current": "not this one"]),
        Route(.owner, .get, "/api/backup"), Route(.owner, .post, "/api/backup"), Route(.owner, .post, "/api/backup/code", ["current": "not this one"]),
        Route(.owner, .get, "/api/backup/plan"), Route(.owner, .put, "/api/backup/plan", ["folder": "/nowhere", "every": "day", "keep": 3]),
        Route(.owner, .delete, "/api/backup/plan"), Route(.owner, .post, "/api/backup/plan/run"),
        Route(.owner, .get, "/api/diagnostics")
    ]

    /// The body of these is a file.
    private static let uploads: Set<String> = ["/api/files", "/api/chat-files", "/api/voice/text"]

    func testEveryAddressIsListed() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/HomeServer").standardizedFileURL
        let pattern = try NSRegularExpression(pattern: #"router\s*\.(get|post|put|patch|delete|head|on)\(\s*"([^"]*)""#)
        var found: Set<String> = []
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let parts = (1...2).map { String(text[Range(match.range(at: $0), in: text)!]) }
                found.insert(parts[0].uppercased() + " " + parts[1])
            }
        }
        let listed = Set(Self.routes.map(\.name))
        XCTAssertGreaterThan(found.count, 50)
        XCTAssertEqual(found.subtracting(listed), [], "Say in AccessTests.routes who may use these.")
        XCTAssertEqual(listed.subtracting(found), [], "These no longer exist.")
    }

    /// Every address with a session that is missing, made up, ended or not entitled.
    func testWhoReachesEachAddress() async throws {
        try await withHome { owner, server, fake, _ in
            let member = Browser(owner.client), off = Browser(owner.client), ended = Browser(owner.client)
            let nobody = Browser(owner.client), guess = Browser(owner.client), alex = Browser(owner.client)
            try await member.join(try await owner.invite("Kim"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await off.join(try await owner.invite("Robin"))
            let robin = try await owner.people()["Robin"]?["id"] as? String ?? ""
            try await owner.call(.patch, "/api/admin/people/\(robin)", ["access": false])
            try await ended.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let old = ended.session
            try await ended.call(.delete, "/api/session", expect: 204)
            ended.session = old
            guess.session = Data.random(32).token

            for route in Self.routes where route.level != .anyone {
                let form = route.method == .get || route.method == .delete ? nil : route.form
                for person in [nobody, guess, off, ended] { try await person.call(route.method, route.path(Self.some), form, expect: 401) }
                if route.level != .signedIn { try await member.call(route.method, route.path(Self.some), form, expect: 403) }
                if route.level == .owner { try await alex.call(route.method, route.path(Self.some), form, expect: 403) }
            }
            for person in [nobody, guess, off, ended, member] { XCTAssertFalse(person.received.contains(secret)) }
            let sent = await fake.requests
            XCTAssertEqual(sent, [])
            XCTAssertEqual(try server.store.people().map(\.name), ["Sam", "Alex", "Kim", "Robin"])
        }
    }

    /// Someone else's IDs work nowhere, whoever tries them, the owner included.
    func testNobodyReachesSomeoneElsesThings() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client), alex = Browser(owner.client), robin = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await robin.join(try await owner.invite("Robin"))

            let chat = try await kim.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "wombat chat"])
            let chatID = try XCTUnwrap(chat["id"] as? String)
            _ = try await kim.finishedReply(in: chatID)
            try await kim.add("wombat.md", Data("- [ ] feed the wombat\n".utf8))
            try await kim.call(.post, "/api/facts", ["title": "wombat fact", "text": "The wombat is called Bo."])
            let files = try await kim.files()
            let file = try XCTUnwrap(files["wombat.md"]), fact = try XCTUnwrap(files["wombat fact"])
            let made = try await kim.object(.post, "/api/digests", ["name": "wombat digest", "files": [file]])
            let digest = try XCTUnwrap((made["digests"] as? [[String: Any]])?.first?["id"] as? String)
            try await kim.call(.post, "/api/digests/\(digest)/run", [:])
            let view = try await kim.object(.post, "/api/digests/\(digest)/schedules", ["frequency": "daily", "hour": 8, "minute": 0, "zone": "UTC"])
            let schedule = try XCTUnwrap((view["schedules"] as? [[String: Any]])?.first?["id"] as? String)
            let run = try XCTUnwrap((view["runs"] as? [[String: Any]])?.first?["id"] as? Int)

            func everything() async throws -> [NSObject?] {
                var all: [NSObject?] = []
                for path in ["chats", "chats/\(chatID)", "files", "files/\(file)", "files/\(fact)", "digests"] {
                    all.append(try await kim.call(.get, "/api/" + path) as? NSObject)
                }
                return all
            }
            let before = try await everything()
            for other in [robin, alex, owner] {
                other.received = ""
                for route in Self.routes where route.level == .signedIn && route.path.contains(":") {
                    let form = route.method == .get || route.method == .delete ? nil : route.form
                    if route.path.contains(":run") {
                        // Removing something that isn't yours changes nothing and says nothing.
                        try await other.call(route.method, route.path(String(run)), form)
                    } else {
                        for id in [chatID, file, fact, digest, schedule] { try await other.call(route.method, route.path(id), form, expect: 404) }
                    }
                }
                try await other.call(.post, "/api/messages", ["chat": chatID, "text": "Go on"], expect: 404)
                try await other.call(.post, "/api/digests", ["name": "Mine", "files": [file]], expect: 404)
                try await other.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "What about Bo?", "files": [fact]], expect: 404)
                try await other.call(.post, "/api/files/search", ["text": "wombat"])
                for list in ["chats", "files", "digests", "usage"] { try await other.call(.get, "/api/" + list) }
                XCTAssertFalse(other.received.contains("wombat"), other.received)
            }
            for list in ["people", "usage", "activity"] { try await owner.call(.get, "/api/admin/" + list) }
            XCTAssertFalse(owner.received.contains("wombat"), "nor do the admin pages say what someone does")
            let after = try await everything()
            XCTAssertEqual(before, after)
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)
        }
    }

    // MARK: Changes while a request is under way

    /// A form that arrives in two parts, with something happening in between.
    private func send(_ route: Route, _ path: String, session: String?, to server: HomeServer,
                      meanwhile: @escaping @Sendable () throws -> Void) async throws -> (status: Int, body: String) {
        let data = Self.uploads.contains(route.path) ? Data("A slow file".utf8) : try JSONSerialization.data(withJSONObject: route.form)
        let half = data.count / 2
        let body = AsyncThrowingStream<ByteBuffer, any Error> { output in
            output.yield(ByteBuffer(bytes: data.prefix(half)))
            Task {
                do {
                    // Long enough for the server to have checked the person and begun reading.
                    try await Task.sleep(for: .milliseconds(40))
                    try meanwhile()
                    output.yield(ByteBuffer(bytes: data.dropFirst(half)))
                    output.finish()
                } catch { output.finish(throwing: error) }
            }
        }
        var headers: HTTPFields = [.origin: "http://localhost", .contentType: Self.uploads.contains(route.path) ? "application/octet-stream" : "application/json",
                                   .init("X-File-Name")!: "Slow.txt"]
        headers[.authorization] = "Bearer " + (session ?? "")
        let request = Request(head: .init(method: route.method, scheme: "http", authority: "localhost", path: path, headerFields: headers),
                              body: .init(asyncSequence: body))
        let context = BasicRequestContext(source: ApplicationRequestContextSource(channel: EmbeddedChannel(), logger: Logger(label: "test")))
        let response = try await server.router().buildResponder().respond(to: request, context: context)
        let writer = Collected()
        try await response.body.write(writer)
        return (Int(response.status.code), String(buffer: writer.box.buffer))
    }

    private final class Box: @unchecked Sendable { var buffer = ByteBuffer() }

    private struct Collected: ResponseBodyWriter {
        let box = Box()
        mutating func write(_ buffer: ByteBuffer) async throws { box.buffer.writeImmutableBuffer(buffer) }
        consuming func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }

    private func forms(_ level: Level) -> [Route] {
        Self.routes.filter { $0.level == level && $0.method != .get && $0.method != .delete && (!$0.form.isEmpty || Self.uploads.contains($0.path)) }
    }

    func testAccessThatEndsWhileAFormArrives() async throws {
        try await withHome { owner, server, fake, provider in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let store = server.store
            let person = try XCTUnwrap(try store.account(named: "Kim")).account, sam = try XCTUnwrap(try store.account(named: "Sam")).account
            try await kim.add("Kept.txt", Data("Kept".utf8))
            let ids = try await kim.files()
            for route in self.forms(.signedIn) {
                try store.setAccess(true, of: person.id, by: sam.id)
                try await kim.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
                var route = route
                // The model exists, so nothing but the ended access is in the way.
                if route.form["provider"] != nil { route.form["provider"] = provider }
                if route.form["files"] != nil { route.form["files"] = [ids["Kept.txt"] ?? ""] }
                let answer = try await self.send(route, route.path(ids["Kept.txt"] ?? ""), session: kim.session, to: server) {
                    try store.setAccess(false, of: person.id, by: sam.id)
                }
                XCTAssertEqual(answer.status, 401, "\(route.name): \(answer.body)")
            }
            XCTAssertEqual(try store.library(of: person.id).entries().map(\.title), ["Kept.txt"])
            XCTAssertEqual(try store.chats(of: person).chats(), [])
            XCTAssertEqual(try store.digests(of: person.id), [])
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 0)
        }
    }

    func testARoleThatEndsWhileAFormArrives() async throws {
        try await withHome { owner, server, _, provider in
            let alex = Browser(owner.client)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            try await Browser(owner.client).join(try await owner.invite("Kim"))
            let store = server.store
            let person = try XCTUnwrap(try store.account(named: "Alex")).account, sam = try XCTUnwrap(try store.account(named: "Sam")).account
            let kim = try XCTUnwrap(try store.account(named: "Kim")).account
            let people = try store.people().map(\.name), models = try store.models(of: try XCTUnwrap(UUID(uuidString: provider)))
            for route in self.forms(.admin) {
                try store.setRole(.admin, of: person.id, by: sam.id)
                let path = route.path(route.path.contains("people") ? kim.id.uuidString : provider)
                let answer = try await self.send(route, path, session: alex.session, to: server) {
                    try store.setRole(.member, of: person.id, by: sam.id)
                }
                XCTAssertEqual(answer.status, 403, "\(route.name): \(answer.body)")
            }
            XCTAssertEqual(try store.people().map(\.name), people)
            XCTAssertEqual(try store.account(named: "Kim")?.status, .active)
            XCTAssertEqual(try store.usage(of: kim.id).limit, nil)
            XCTAssertEqual(try store.providers().map(\.name), ["Fake"])
            XCTAssertEqual(try store.models(of: try XCTUnwrap(UUID(uuidString: provider))), models)
            XCTAssertEqual(try store.instructions(), ChatInstructions.defaultText)
        }
    }

    /// Messages sent from two browsers at the moment access ends are either stopped or never sent.
    func testNothingIsSentOnceAccessHasEnded() async throws {
        try await withHome { owner, server, fake, provider in
            let first = Browser(owner.client), second = Browser(owner.client)
            try await first.join(try await owner.invite("Kim"))
            try await second.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let kim = try XCTUnwrap(try server.store.account(named: "Kim")).account
            let sessions = [first.session, second.session]
            let client = owner.client
            await withTaskGroup(of: Void.self) { group in
                for number in 0..<24 {
                    group.addTask {
                        let form = #"{"provider":"\#(provider)","model":"small","text":"please wait \#(number)"}"#
                        _ = try? await client.execute(uri: "/api/messages", method: .post, headers: [
                            .authorization: "Bearer " + (sessions[number % 2] ?? ""), .origin: "http://localhost", .contentType: "application/json"
                        ], body: ByteBuffer(string: form)) { $0 }
                    }
                }
                group.addTask { _ = try? await owner.call(.patch, "/api/admin/people/\(kim.id)", ["access": false]) }
            }
            let chats = try server.store.chats(of: kim)
            let replies = try chats.chats().flatMap { try chats.messages(in: $0.id) }.filter { $0.role == "assistant" }
            XCTAssertLessThanOrEqual(replies.count, ReplyCenter.perPerson)
            XCTAssertTrue(replies.allSatisfy { $0.state == .stopped }, "\(replies)")
            // Nothing arrives later either.
            try await Task.sleep(for: .milliseconds(150))
            let sent = await fake.requests.count
            XCTAssertLessThanOrEqual(sent, replies.count)
            await fake.release()
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(try chats.chats().flatMap { try chats.messages(in: $0.id) }.filter { $0.role == "assistant" }, replies)
            first.session = sessions[0]
            try await first.call(.get, "/api/chats", expect: 401)
            try await second.call(.get, "/api/chats", expect: 401)
        }
    }

    // MARK: Several browsers at once

    func testTwoBrowsersOfOnePersonShareAReply() async throws {
        try await withHome { owner, server, fake, provider in
            let laptop = Browser(owner.client), phone = Browser(owner.client)
            try await laptop.join(try await owner.invite("Kim"))
            try await phone.call(.post, "/api/session", ["name": "Kim", "password": "a family password"])
            let chat = try await laptop.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let id = try XCTUnwrap(chat["id"] as? String)
            // The other browser can't send into the same chat meanwhile, so nothing is asked twice.
            try await phone.call(.post, "/api/messages", ["chat": id, "text": "please wait too"], expect: 409)
            @Sendable func follow(_ browser: Browser) async throws -> String {
                try await browser.client.execute(uri: "/api/chats/\(id)/reply", method: .get,
                                                 headers: [.authorization: "Bearer " + (browser.session ?? "")]) { String(buffer: $0.body) }
            }
            async let one = follow(laptop)
            async let two = follow(phone)
            try await Task.sleep(for: .milliseconds(200))
            // A role change doesn't interrupt what someone is reading.
            let kim = try XCTUnwrap(try server.store.account(named: "Kim")).account
            try await owner.call(.patch, "/api/admin/people/\(kim.id)", ["role": "admin"])
            for browser in [laptop, phone] { try await browser.call(.get, "/api/admin/people") }
            await fake.release()
            for text in try await [one, two] { XCTAssertTrue(text.contains(#""state":"done""#), text) }
            try await owner.call(.patch, "/api/admin/people/\(kim.id)", ["role": "member"])
            for browser in [laptop, phone] {
                try await browser.call(.get, "/api/admin/people", expect: 403)
                let state = try await browser.object(.get, "/api/state")
                XCTAssertEqual((state["account"] as? [String: Any])?["role"] as? String, "member", "how an open page learns of it")
            }
            // Signing out in one leaves the other alone.
            try await phone.call(.delete, "/api/session", expect: 204)
            try await phone.call(.get, "/api/chats", expect: 401)
            try await laptop.call(.get, "/api/chats")
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1)
        }
    }

    /// Requests race with a change of role. Once the change is confirmed, none succeeds.
    func testAdminRequestsRacingWithADemotion() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client), alex = Browser(client)
            try await self.setUp(owner, server)
            try await alex.join(try await owner.invite("Alex", role: "admin"))
            let id = try XCTUnwrap(try server.store.account(named: "Alex")).account.id
            let session = alex.session ?? ""
            @Sendable func invite(_ name: String) async throws -> Int {
                try await client.execute(uri: "/api/admin/people", method: .post, headers: [
                    .authorization: "Bearer " + session, .origin: "http://localhost", .contentType: "application/json"
                ], body: ByteBuffer(string: #"{"name":"\#(name)","role":"member"}"#)) { Int($0.status.code) }
            }
            let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
                for number in 0..<20 { group.addTask { try await invite("Guest \(number)") } }
                group.addTask { try await owner.call(.patch, "/api/admin/people/\(id)", ["role": "member"]); return 0 }
                return try await group.reduce(into: [Int]()) { $0.append($1) }
            }
            XCTAssertTrue(statuses.allSatisfy { [0, 200, 403].contains($0) }, "\(statuses)")
            let guests = try server.store.people().filter { $0.name.hasPrefix("Guest") }
            XCTAssertEqual(guests.count, statuses.filter { $0 == 200 }.count, "every answer is true")
            XCTAssertTrue(guests.allSatisfy { $0.linkExpires == nil }, "links end with the maker's role")
            let late = try await invite("Late")
            XCTAssertEqual(late, 403)
        }
    }
}
