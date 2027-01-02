import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer

let secret = "synthetic-provider-key-7Q2"

/// A stand-in AI provider on this machine. It speaks the OpenAI-compatible format and records what it receives.
actor FakeProvider {
    private(set) var requests: [String] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private var catalog = ["small", "large"]

    func list(_ models: [String]) { catalog = models }

    private(set) var failure: (status: Int, body: String, wait: Int?)?

    /// Makes every message fail this way until it is called with nil.
    func fail(_ status: Int?, _ body: String = "{}", wait: Int? = nil) { failure = status.map { ($0, body, wait) } }

    /// Makes every reply end this way before any text.
    private(set) var silence: String?
    func silent(_ reason: String?) { silence = reason }

    func record(_ body: String) { requests.append(body) }

    /// Checks of children's questions, kept apart from the questions themselves.
    private(set) var checks: [String] = []
    /// How it sorts them. Nil makes a check fail before it is answered.
    private(set) var finding: String? = #"{"topics":[],"worry":"none"}"#
    func sort(_ topics: [String] = [], worry: String = "none") {
        finding = #"{"topics":[\#(topics.map { "\"\($0)\"" }.joined(separator: ","))],"worry":"\#(worry)"}"#
    }
    func sort(reply: String?) { finding = reply }
    func check(_ body: String) -> String? {
        checks.append(body)
        return finding
    }

    /// What was asked about searching, and what reached the search service.
    private(set) var plans: [String] = []
    private(set) var searches: [(words: String, body: String, key: String)] = []
    private(set) var plan = "NONE"
    private(set) var found: (status: Int, body: String) = (200, #"{"results":[]}"#)
    func search(_ words: String?, _ found: String = #"{"results":[]}"#, status: Int = 200) {
        plan = words.map { "SEARCH: " + $0 } ?? "NONE"
        self.found = (status, found)
    }
    func plan(_ body: String) -> String {
        plans.append(body)
        return plan
    }
    func searched(_ body: String, _ key: String) -> (status: Int, body: String) {
        let form = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        searches.append(((form?["query"] ?? form?["q"]) as? String ?? "", body, key))
        return found
    }

    /// Lets replies that were asked to wait finish.
    func release() {
        open = true
        held.forEach { $0.resume() }
        held = []
    }

    func wait() async {
        if !open { await withCheckedContinuation { held.append($0) } }
    }

    nonisolated func router() -> Router<BasicRequestContext> {
        let router = Router()
        router.get("/v1/models") { request, _ in
            guard request.headers[.authorization] == "Bearer " + secret else {
                return Response(status: .unauthorized, body: .init(byteBuffer: ByteBuffer(string: "bad key " + secret)))
            }
            return Response(status: .ok, body: .init(byteBuffer: ByteBuffer(bytes: try JSONEncoder().encode(["data": await self.catalog.map { ["id": $0] }]))))
        }
        router.post("/v1/search") { request, _ in
            var request = request
            let key = request.headers[.authorization] ?? request.headers[.init("X-Subscription-Token")!] ?? ""
            let (status, answer) = await self.searched(String(buffer: try await request.collectBody(upTo: 100_000)), key)
            return Response(status: .init(code: status), body: .init(byteBuffer: ByteBuffer(string: answer)))
        }
        router.get("/moved/models") { _, _ in Response.redirect(to: "/v1/models") }
        router.post("/v1/chat/completions") { request, _ in
            var request = request
            let body = String(buffer: try await request.collectBody(upTo: 1_000_000))
            if body.contains("You sort what a child wrote") {
                let finding = await self.check(body)
                if body.contains("slow check") { await self.wait() }
                guard let finding else { return Response(status: .serviceUnavailable) }
                let pieces = [["choices": [["delta": ["content": finding], "finish_reason": "stop"]]], ["choices": [], "usage": ["prompt_tokens": 40, "completion_tokens": 9]]] as [[String: Any]]
                let lines = try pieces.map { "data: " + String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n\n" }
                return Response(status: .ok, headers: [.contentType: "text/event-stream"], body: .init(byteBuffer: ByteBuffer(string: lines.joined() + "data: [DONE]\n\n")))
            }
            if body.contains("You decide whether Home searches the web") {
                let plan = await self.plan(body)
                if body.contains("slow plan") { await self.wait() }
                let pieces = [["choices": [["delta": ["content": plan], "finish_reason": "stop"]]], ["choices": [], "usage": ["prompt_tokens": 30, "completion_tokens": 5]]] as [[String: Any]]
                let lines = try pieces.map { "data: " + String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n\n" }
                return Response(status: .ok, headers: [.contentType: "text/event-stream"], body: .init(byteBuffer: ByteBuffer(string: lines.joined() + "data: [DONE]\n\n")))
            }
            await self.record(body)
            if body.contains("please miss") { return Response(status: .notFound) }
            if let failure = await self.failure {
                return Response(status: .init(code: failure.status), headers: failure.wait.map { [.retryAfter: String($0)] } ?? [:],
                                body: .init(byteBuffer: ByteBuffer(string: failure.body)))
            }
            if body.contains("please fail") {
                return Response(status: .tooManyRequests, body: .init(byteBuffer: ByteBuffer(string: "quota for " + secret)))
            }
            return Response(status: .ok, headers: [.contentType: "text/event-stream"], body: .init { writer in
                func send(_ text: String) async throws { try await writer.write(ByteBuffer(string: "data: " + text + "\n\n")) }
                if let reason = await self.silence {
                    try await send(#"{"choices":[{"delta":{},"finish_reason":"\#(reason)"}]}"#)
                    try await send("[DONE]")
                    return try await writer.finish(nil)
                }
                try await send(#"{"choices":[{"delta":{"content":"Hello "}}]}"#)
                if body.contains("please wait") { await self.wait() }
                if body.contains("please cite") { try await send(#"{"choices":[{"delta":{"content":"[S1] and [S9] "}}]}"#) }
                if !body.contains("please drop") {
                    try await send(#"{"choices":[{"delta":{"content":"there"},"finish_reason":"stop"}]}"#)
                    try await send(#"{"choices":[],"usage":{"prompt_tokens":11,"completion_tokens":2}}"#)
                    if body.contains("please break") { throw CancellationError() }
                    try await send("[DONE]")
                    // Some servers leave the connection open after the reply.
                    if body.contains("please linger") { await self.wait() }
                }
                try await writer.finish(nil)
            })
        }
        return router
    }
}

/// A browser-like caller that keeps the session and remembers every byte it was sent.
final class Browser {
    let client: any TestClientProtocol
    private let lock = NSLock()
    private var signedIn: String?
    private var replies = ""

    /// A test may send several requests at once, and each one adds to these.
    var session: String? {
        get { lock.withLock { signedIn } }
        set { lock.withLock { signedIn = newValue } }
    }
    /// Every reply so far.
    var received: String {
        get { lock.withLock { replies } }
        set { lock.withLock { replies = newValue } }
    }

    init(_ client: any TestClientProtocol) { self.client = client }

    @discardableResult
    func call(_ method: HTTPRequest.Method, _ path: String, _ body: [String: Any]? = nil, origin: String? = "http://localhost",
              expect status: Int = 200) async throws -> Any? {
        var headers = HTTPFields()
        if let session { headers[.authorization] = "Bearer " + session }
        if method != .get, let origin { headers[.origin] = origin }
        if body != nil { headers[.contentType] = "application/json" }
        let data = try body.map { ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: $0)) }
        let response = try await client.execute(uri: path, method: method, headers: headers, body: data) { $0 }
        let reply = String(buffer: response.body) + response.headers.map(\.description).joined()
        lock.withLock { replies += reply }
        XCTAssertEqual(Int(response.status.code), status, "\(method) \(path): \(String(buffer: response.body))")
        XCTAssertNil(response.headers[.setCookie], "browsers send cookies to every port of a host")
        let object = try? JSONSerialization.jsonObject(with: Data(response.body.readableBytesView))
        if let started = (object as? [String: Any])?["session"] as? String { session = started }
        return object
    }

    func object(_ method: HTTPRequest.Method, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        let reply = try await call(method, path, body)
        return try XCTUnwrap(reply as? [String: Any])
    }

    /// Returns the secret part of the new person's link.
    func invite(_ name: String, role: String = "member") async throws -> String {
        let view = try await object(.post, "/api/admin/people", ["name": name, "role": role])
        return try XCTUnwrap(view["link"] as? String)
    }

    func passwordLink(for id: String) async throws -> String {
        let view = try await object(.post, "/api/admin/people/\(id)/link", [:])
        return try XCTUnwrap(view["link"] as? String)
    }

    func join(_ link: String, password: String = "a family password") async throws {
        session = nil
        try await call(.post, "/api/join", ["code": link, "password": password])
    }

    /// The people an admin sees, by name.
    func people() async throws -> [String: [String: Any]] {
        let view = try await object(.get, "/api/admin/people")
        let people = try XCTUnwrap(view["people"] as? [[String: Any]]).compactMap { $0["person"] as? [String: Any] }
        return Dictionary(uniqueKeysWithValues: people.map { ($0["name"] as? String ?? "", $0) })
    }

    /// Adds a file the way the page does and returns the list that follows.
    @discardableResult
    func add(_ name: String, _ content: Data, shared: Bool = false, project: String? = nil, to path: String = "/api/files", expect status: Int = 200) async throws -> [String: Any] {
        let response = try await client.execute(uri: path + (project.map { "?project=\($0)" } ?? (shared ? "?shared=true" : "")), method: .post, headers: [
            .authorization: "Bearer " + (session ?? ""), .origin: "http://localhost", .contentType: "application/octet-stream",
            .init("X-File-Name")!: name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        ], body: ByteBuffer(bytes: content)) { $0 }
        XCTAssertEqual(Int(response.status.code), status, String(buffer: response.body))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any])
    }

    /// The IDs of the files and facts this person sees, by title.
    /// Approves every task as the page would, with what the list says.
    func approveTasks(days: Int = 30) async throws {
        for task in try await object(.get, "/api/tasks")["tasks"] as? [[String: Any]] ?? [] {
            try await call(.post, "/api/tasks/\(task["id"] as? String ?? "")/approval", ["scope": task["scope"] as? String ?? "", "days": days])
        }
    }

    func files() async throws -> [String: String] {
        let view = try await object(.get, "/api/files")
        let entries = try XCTUnwrap(view["files"] as? [[String: Any]]).compactMap { $0["entry"] as? [String: Any] }
        return Dictionary(uniqueKeysWithValues: entries.map { ($0["title"] as? String ?? "", $0["id"] as? String ?? "") })
    }

    /// Waits for the saved reply, as a page does after its stream ends.
    func finishedReply(in chat: String) async throws -> [String: Any] {
        for _ in 0..<200 {
            let saved = try await object(.get, "/api/chats/\(chat)")
            let messages = try XCTUnwrap(saved["messages"] as? [[String: Any]])
            if let last = messages.last, last["state"] as? String != "pending" { return last }
            try await Task.sleep(for: .milliseconds(25))
        }
        struct NeverFinished: Error {}
        throw NeverFinished()
    }
}

extension HomeServer {
    /// Runs what is due as if no time passed meanwhile.
    func runDueTasks(now: Date) async throws { try await runDueTasks(clock: { now }) }
}

class HomeTestCase: XCTestCase {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let key = Data(repeating: 4, count: 32)

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func server() throws -> HomeServer { try HomeServer(folder: folder, key: key) }

    func setUp(_ browser: Browser, _ server: HomeServer) async throws {
        try await browser.call(.post, "/api/setup", ["code": server.setupCode, "name": "Sam", "password": "correct horse battery"])
    }

    func turnOff(_ feature: HomeFeature, _ server: HomeServer) throws {
        try server.store.turn([feature: false], by: try XCTUnwrap(try server.store.people().first { $0.role == .owner }).id)
    }

    /// Runs with an owner signed in, one provider added and its "small" model turned on.
    func withHome(tasks: Bool = false, children: Bool = false, _ body: @escaping (Browser, HomeServer, FakeProvider, String) async throws -> Void) async throws {
        let fake = FakeProvider()
        try await Application(router: fake.router()).test(.live) { provider in
            let address = "http://localhost:\(try XCTUnwrap(provider.port))/v1"
            // No test can reach a real search service.
            let server = try HomeServer(folder: self.folder, key: self.key, features: Set((tasks ? [.questions] : []) + (children ? [.children] : [])),
                                        search: URL(string: address + "/search"))
            try await server.application().test(.router) { client in
                let browser = Browser(client)
                try await self.setUp(browser, server)
                let added = try await browser.object(.post, "/api/admin/providers",
                                                     ["name": "Fake", "kind": "compatible", "address": address, "key": secret])
                let id = try XCTUnwrap(added["id"] as? String)
                try await browser.call(.put, "/api/admin/providers/\(id)/models", ["model": "small", "enabled": true])
                try await body(browser, server, fake, id)
            }
            await fake.release()
        }
    }
}

final class HomeServerTests: HomeTestCase {
    func testATestCanSendRequestsAtOnce() async throws {
        try await withHome { browser, _, _, _ in
            browser.received = ""
            try await browser.call(.get, "/api/chats")
            let length = browser.received.utf8.count
            XCTAssertGreaterThan(length, 0)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<200 { group.addTask { _ = try? await browser.call(.get, "/api/chats") } }
            }
            XCTAssertEqual(browser.received.utf8.count, length * 201, "no reply is lost")
        }
    }

    func testSetupNeedsTheCodeAndHappensOnce() async throws {
        let server = try server()
        XCTAssertTrue(try server.entrance().absoluteString.hasSuffix("#setup=" + server.setupCode))
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            let state = try await browser.object(.get, "/api/state")
            XCTAssertEqual(state["needsSetup"] as? Bool, true)
            try await browser.call(.post, "/api/setup", ["code": "guess", "name": "Eve", "password": "correct horse battery"], expect: 403)
            try await browser.call(.post, "/api/setup", ["code": server.setupCode, "name": "Sam", "password": "short"], expect: 400)
            try await self.setUp(browser, server)
            try await browser.call(.post, "/api/setup", ["code": server.setupCode, "name": "Eve", "password": "correct horse battery"], expect: 409)
        }
        XCTAssertNil(try server.entrance().fragment)
    }

    func testSignInSignOutAndGuessing() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            try await self.setUp(owner, server)
            let session = owner.session
            try await owner.call(.get, "/api/chats")
            try await owner.call(.delete, "/api/session", expect: 204)
            owner.session = session
            try await owner.call(.get, "/api/chats", expect: 401)

            let other = Browser(client)
            try await other.call(.get, "/api/admin/providers", expect: 401)
            try await other.call(.post, "/api/session", ["name": "SAM", "password": "correct horse battery"])
            for _ in 0..<5 { try await other.call(.post, "/api/session", ["name": "Sam", "password": "wrong password"], expect: 401) }
            // Even the right password has to wait now.
            try await other.call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"], expect: 429)
            // A look-alike spelling finds the same account, so it shares the wait.
            try await other.call(.post, "/api/session", ["name": "\u{FF33}\u{FF41}\u{FF4D}", "password": "correct horse battery"], expect: 429)
        }
    }

    func testMadeUpNamesDoNotClearAWait() async throws {
        let guardian = SignInGuard()
        let now = Date()
        for _ in 0..<5 { try await guardian.begin("Sam", now: now) }
        for number in 0..<2500 { try await guardian.begin("made up \(number)", now: now.addingTimeInterval(60)) }
        // The first wait has passed, so one more attempt is allowed and the next wait is longer.
        try await guardian.begin("Sam", now: now.addingTimeInterval(61))
        do {
            try await guardian.begin("Sam", now: now.addingTimeInterval(61))
            XCTFail("The earlier attempts were forgotten.")
        } catch { XCTAssertEqual(error as? HomeError, .wait(30)) }
    }

    func testAChangeCannotReviveARemovedProvider() throws {
        let store = try HomeStore(folder: folder, key: key)
        let old = Provider(id: UUID(), name: "Fake", kind: .openAI, address: URL(string: "https://example.com/v1")!, key: secret)
        let renamed = Provider(id: old.id, name: "Renamed", kind: old.kind, address: old.address, key: old.key)
        try store.add(old)
        try store.replace(old, with: renamed)
        XCTAssertThrowsError(try store.replace(old, with: old), "a stale copy must not undo the rename")
        XCTAssertEqual(try store.providers().map(\.name), ["Renamed"])
        try store.deleteProvider(old.id)
        XCTAssertThrowsError(try store.replace(renamed, with: old))
        XCTAssertTrue(try store.providers().isEmpty)
    }

    func testANewKeyForgetsWhatModelsDid() throws {
        let store = try HomeStore(folder: folder, key: key)
        let old = Provider(id: UUID(), name: "Fake", kind: .openAI, address: URL(string: "https://example.com/v1")!, key: secret)
        try store.add(old)
        try store.setModel("small", enabled: true, of: old.id)
        try store.record(.replied, for: "small", of: old)
        let renamed = Provider(id: old.id, name: "Renamed", kind: old.kind, address: old.address, key: old.key)
        try store.replace(old, with: renamed)
        XCTAssertEqual(try store.models(of: old.id).map(\.trial), [.answered])
        let changed = Provider(id: old.id, name: "Renamed", kind: old.kind, address: old.address, key: "another-synthetic-key")
        try store.replace(renamed, with: changed)
        XCTAssertEqual(try store.models(of: old.id).map(\.trial), [.untried])
        // A reply that began with the old key finishes later.
        try store.record(.replied, for: "small", of: old)
        XCTAssertEqual(try store.models(of: old.id).map(\.trial), [.untried])
        XCTAssertEqual(try store.models(of: old.id).map(\.enabled), [true])
    }

    func testRemainingChatsCountAsData() throws {
        XCTAssertFalse(HomeServer.hasData(in: folder))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("chats-someone.v1.db"))
        XCTAssertTrue(HomeServer.hasData(in: folder))
    }

    func testOtherWebsitesAreTurnedAway() async throws {
        let server = try server()
        try await server.application().test(.router) { client in
            let browser = Browser(client)
            let form: [String: Any] = ["code": server.setupCode, "name": "Eve", "password": "correct horse battery"]
            try await browser.call(.post, "/api/setup", form, origin: "https://evil.example", expect: 403)
            try await browser.call(.post, "/api/setup", form, origin: nil, expect: 403)
            try await browser.call(.post, "/api/setup", form, origin: "http://localhost:9999", expect: 403)
            let page = try await client.execute(uri: "/", method: .get) { $0 }
            XCTAssertEqual(page.status, .ok)
            XCTAssertTrue(page.headers[.contentSecurityPolicy]?.contains("default-src 'none'") == true)
        }
        // A real connection, so the request can carry a hostile host name.
        try await server.application().test(.live) { client in
            var request = URLRequest(url: URL(string: "http://localhost:\(try XCTUnwrap(client.port))/api/state")!)
            let (_, fine) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((fine as? HTTPURLResponse)?.statusCode, 200)
            request.setValue("evil.example", forHTTPHeaderField: "Host")
            let (_, refused) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((refused as? HTTPURLResponse)?.statusCode, 403)
        }
    }

    func testChatKeepsHistoryAndCountsTokens() async throws {
        try await withHome { browser, server, fake, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "First"])
            let id = try XCTUnwrap(chat["id"] as? String)
            let first = try await browser.finishedReply(in: id)
            XCTAssertEqual(first["text"] as? String, "Hello there")
            XCTAssertEqual(first["state"] as? String, "done")
            let account = try XCTUnwrap(try server.store.account(named: "sam")?.0)
            XCTAssertEqual(try server.store.chats(of: account).usage(of: try XCTUnwrap(first["id"] as? Int)), TokenUsage(input: 11, output: 2))

            // A failed question stays visible but is not sent again with the next one.
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "please fail"])
            let failed = try await browser.finishedReply(in: id)
            XCTAssertEqual(failed["state"] as? String, "failed")
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Second"])
            _ = try await browser.finishedReply(in: id)
            let requests = await fake.requests
            let sent = try XCTUnwrap(requests.last)
            XCTAssertTrue(sent.contains("First") && sent.contains("Hello there") && sent.contains("Second"))
            XCTAssertFalse(sent.contains("please fail"))

            // A reply that ends without the provider saying so is not treated as complete.
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "please drop"])
            let dropped = try await browser.finishedReply(in: id)
            XCTAssertEqual(dropped["state"] as? String, "failed")
            XCTAssertEqual(dropped["text"] as? String, "Hello ")

            try await browser.call(.post, "/api/messages", ["provider": provider, "model": "large", "text": "Not turned on"], expect: 404)
            try await browser.call(.delete, "/api/chats/\(id)", expect: 204)
            try await browser.call(.get, "/api/chats/\(id)", expect: 404)
        }
    }

    func testAReplyOutlivesThePageAndCanBeStopped() async throws {
        try await withHome { browser, server, fake, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let id = try XCTUnwrap(chat["id"] as? String)
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "Too soon"], expect: 409)
            try await browser.call(.post, "/api/chats/\(id)/stop", [:], expect: 204)
            let stopped = try await browser.finishedReply(in: id)
            XCTAssertEqual(stopped["state"] as? String, "stopped")

            // Two pages can follow the same reply, and one that joins late still gets all of it.
            try await browser.call(.post, "/api/messages", ["chat": id, "text": "please wait again"])
            async let follower = browser.client.execute(uri: "/api/chats/\(id)/reply", method: .get, headers: [.authorization: "Bearer " + (browser.session ?? "")]) { $0 }
            try await Task.sleep(for: .milliseconds(200))
            await fake.release()
            let stream = String(buffer: try await follower.body)
            XCTAssertTrue(stream.contains("Hello"), stream)
            XCTAssertTrue(stream.contains(#""state":"done""#), stream)
            let last = try await browser.finishedReply(in: id)
            XCTAssertEqual(last["text"] as? String, "Hello there")
        }
    }

    func testACompleteReplyIsKeptHoweverTheConnectionEnds() async throws {
        try await withHome { browser, _, _, provider in
            for prompt in ["please break", "please linger"] {
                let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": prompt])
                let reply = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
                XCTAssertEqual(reply["state"] as? String, "done", prompt)
                XCTAssertEqual(reply["text"] as? String, "Hello there", prompt)
            }
        }
    }

    func testAChatNeverMovesToAnotherAddress() async throws {
        let second = FakeProvider()
        try await Application(router: second.router()).test(.live) { other in
            let address = "http://localhost:\(try XCTUnwrap(other.port))/v1"
            try await self.withHome { browser, _, first, provider in
                let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Private history"])
                let id = try XCTUnwrap(chat["id"] as? String)
                _ = try await browser.finishedReply(in: id)
                try await browser.call(.patch, "/api/admin/providers/\(provider)", ["address": address, "key": secret], expect: 400)
                try await browser.call(.post, "/api/messages", ["chat": id, "text": "Second"])
                _ = try await browser.finishedReply(in: id)
                let atFirst = await first.requests.count
                XCTAssertEqual(atFirst, 2)

                // Moving means adding the address as a new provider. The old chat does not follow.
                let added = try await browser.object(.post, "/api/admin/providers",
                                                     ["name": "Fake", "kind": "compatible", "address": address, "key": secret])
                try await browser.call(.put, "/api/admin/providers/\(try XCTUnwrap(added["id"] as? String))/models", ["model": "small", "enabled": true])
                try await browser.call(.delete, "/api/admin/providers/\(provider)", expect: 204)
                try await browser.call(.post, "/api/messages", ["chat": id, "text": "Third"], expect: 404)
                let atSecond = await second.requests
                XCTAssertEqual(atSecond, [])
            }
        }
    }

    func testACookieCannotSignIn() async throws {
        try await withHome { browser, _, _, _ in
            let session = try XCTUnwrap(browser.session)
            for path in ["/api/chats", "/api/models", "/api/admin/providers"] {
                for name in ["localgpt_home", "session"] {
                    let status = try await browser.client.execute(uri: path, method: .get, headers: [.cookie: "\(name)=\(session)"]) { $0.status }
                    XCTAssertEqual(status, .unauthorized, path)
                }
            }
        }
    }

    func testModelsAreLabeledByWhatIsKnown() async throws {
        try await withHome { browser, server, fake, provider in
            let path = "/api/admin/providers/\(provider)"
            func models(_ method: HTTPRequest.Method, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: String] {
                let view = try await browser.object(method, path, body)
                let list = try XCTUnwrap(view["models"] as? [[String: Any]])
                return Dictionary(uniqueKeysWithValues: list.map { model in
                    let marks = ["enabled", "canChat"].filter { model[$0] as? Bool == true }
                        + (model["trial"] as? Int == 1 ? ["answered"] : [])
                    return (model["id"] as? String ?? "", ([model["source"] as? String ?? ""] + marks).joined(separator: " "))
                })
            }
            await fake.list(["small", "nvidia/embed-qa-4", "mystery"])
            var found = try await models(.post, path + "/refresh", [:])
            XCTAssertEqual(found, ["small": "listed enabled canChat", "nvidia/embed-qa-4": "listed", "mystery": "listed canChat"])
            try await browser.call(.put, path + "/models", ["model": "nvidia/embed-qa-4", "enabled": true], expect: 400)

            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"])
            _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            try await browser.call(.put, path + "/models", ["model": "typed-in", "enabled": true])
            // The list drops a model the family uses. It stays, with a label.
            await fake.list(["mystery"])
            found = try await models(.post, path + "/refresh", [:])
            XCTAssertEqual(found, ["small": "dropped enabled canChat answered", "typed-in": "manual enabled canChat",
                                   "mystery": "listed canChat"])
            await fake.list(["mystery", "small", "typed-in"])
            found = try await models(.post, path + "/refresh", [:])
            XCTAssertEqual(found["small"], "listed enabled canChat answered")
            XCTAssertEqual(found["typed-in"], "listed enabled canChat")
        }
    }

    func testAModelThatIsNotFound() async throws {
        try await withHome { browser, _, fake, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please miss"])
            let id = try XCTUnwrap(chat["id"] as? String)
            let reply = try await browser.finishedReply(in: id)
            XCTAssertEqual(reply["state"] as? String, "failed")
            let saved = try await browser.object(.get, "/api/chats/\(id)")
            XCTAssertEqual(saved["notFound"] as? Bool, true)
            XCTAssertEqual((saved["chat"] as? [String: Any])?["model"] as? String, "small")
            let choices = try await browser.call(.get, "/api/models") as? [[String: Any]]
            XCTAssertEqual(choices?.map { $0["trial"] as? Int }, [2])
            let sent = await fake.requests.count
            XCTAssertEqual(sent, 1, "a failed question must not be sent again")

            // A later reply clears the mark.
            let next = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Hi"])
            _ = try await browser.finishedReply(in: try XCTUnwrap(next["id"] as? String))
            let after = try await browser.call(.get, "/api/models") as? [[String: Any]]
            XCTAssertEqual(after?.map { $0["trial"] as? Int }, [1])
        }
    }

    func testTheKeyNeverLeavesTheServer() async throws {
        try await withHome { browser, _, fake, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please fail"])
            _ = try await browser.finishedReply(in: try XCTUnwrap(chat["id"] as? String))
            try await browser.call(.get, "/api/admin/providers")
            try await browser.call(.get, "/api/models")
            try await browser.call(.post, "/api/admin/providers/\(provider)/refresh", [:])
            // A wrong key is refused, and the saved one stays.
            try await browser.call(.patch, "/api/admin/providers/\(provider)", ["key": "another-wrong-key"], expect: 400)
            XCTAssertFalse(browser.received.contains(secret))
            XCTAssertTrue(browser.received.contains(#""keyEnding":"-7Q2""#))
            let bodies = await fake.requests.joined()
            XCTAssertFalse(bodies.contains(secret))
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 4)
        for file in files {
            let bytes = try Data(contentsOf: file)
            for text in [secret, "please fail", "small", "SQLite format"] {
                XCTAssertNil(bytes.range(of: Data(text.utf8)), "\(text) is readable in \(file.lastPathComponent)")
            }
        }
    }

    func testRedirectsAreNotFollowed() async throws {
        let fake = FakeProvider()
        let server = try server()
        try await Application(router: fake.router()).test(.live) { provider in
            let port = try XCTUnwrap(provider.port)
            try await server.application().test(.router) { client in
                let browser = Browser(client)
                try await self.setUp(browser, server)
                try await browser.call(.post, "/api/admin/providers",
                                       ["name": "Moved", "kind": "compatible", "address": "http://localhost:\(port)/moved", "key": secret], expect: 400)
                let saved = try await browser.call(.get, "/api/admin/providers") as? [Any]
                XCTAssertEqual(saved?.count, 0)
            }
        }
    }

    func testRestartKeepsDataAndClosesUnfinishedReplies() async throws {
        try await withHome { browser, _, _, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"])
            let id = try XCTUnwrap(chat["id"] as? String)
            // Open the same files as a restarted server would, while the first never gets to finish.
            let restarted = try HomeServer(folder: self.folder, key: self.key)
            try await restarted.application().test(.router) { client in
                let again = Browser(client)
                try await again.call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"])
                let reply = try await again.finishedReply(in: id)
                XCTAssertEqual(reply["state"] as? String, "failed")
                XCTAssertFalse((reply["note"] as? String ?? "").isEmpty)
            }
        }
        XCTAssertThrowsError(try HomeServer(folder: folder, key: Data(repeating: 5, count: 32)))
        XCTAssertNoThrow(try server())
    }

    func testMembersCannotManageAndChatsStayPrivate() async throws {
        try await withHome { browser, server, _, provider in
            let chat = try await browser.object(.post, "/api/messages", ["provider": provider, "model": "small", "text": "Private"])
            let id = try XCTUnwrap(chat["id"] as? String)
            _ = try await browser.finishedReply(in: id)
            let other = Browser(browser.client)
            try await other.join(try await browser.invite("Kim"))
            try await other.call(.get, "/api/models")
            try await other.call(.get, "/api/admin/providers", expect: 403)
            try await other.call(.delete, "/api/admin/providers/\(provider)", expect: 403)
            try await other.call(.put, "/api/admin/instructions", ["text": "Mine now"], expect: 403)
            for (method, path) in [(HTTPRequest.Method.get, ""), (.delete, ""), (.get, "/reply")] {
                try await other.call(method, "/api/chats/\(id)\(path)", expect: 404)
            }
            let chats = try await other.call(.get, "/api/chats") as? [Any]
            XCTAssertEqual(chats?.count, 0)
        }
    }
}
