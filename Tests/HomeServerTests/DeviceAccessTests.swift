import ChatCore
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import NIOEmbedded
import NIOPosix
import XCTest
@testable import HomeServer

/// A browser on another device, as Home sees it behind a private network's proxy on the same Mac.
private final class Remote {
    static let address = "https://home.example.ts.net"

    let server: HomeServer
    var authority = "home.example.ts.net"
    var origin: String? = Remote.address
    var session: String?
    var secret: String?
    var extra: HTTPFields = [:]
    var received = ""

    init(_ server: HomeServer) { self.server = server }

    private final class Box: @unchecked Sendable { var buffer = ByteBuffer() }

    private struct Collected: ResponseBodyWriter {
        let box = Box()
        mutating func write(_ buffer: ByteBuffer) async throws { box.buffer.writeImmutableBuffer(buffer) }
        consuming func finish(_ trailingHeaders: HTTPFields?) async throws {}
    }

    func send(_ method: HTTPRequest.Method, _ path: String, _ body: [String: Any]? = nil) async throws -> (status: Int, body: String) {
        var headers = extra
        if let session { headers[.authorization] = "Bearer " + session }
        if let secret { headers[DeviceAccess.deviceHeader] = secret }
        if method != .get { headers[.origin] = origin }
        if body != nil { headers[.contentType] = "application/json" }
        let data = try body.map { ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: $0)) } ?? ByteBuffer()
        let request = Request(head: .init(method: method, scheme: "http", authority: authority, path: path, headerFields: headers), body: .init(buffer: data))
        let context = BasicRequestContext(source: ApplicationRequestContextSource(channel: EmbeddedChannel(), logger: Logger(label: "test")))
        let response = try await server.router().buildResponder().respond(to: request, context: context)
        let writer = Collected()
        try await response.body.write(writer)
        let text = String(buffer: writer.box.buffer)
        received += text
        return (Int(response.status.code), text)
    }

    @discardableResult
    func call(_ method: HTTPRequest.Method, _ path: String, _ body: [String: Any]? = nil, expect status: Int = 200) async throws -> Any? {
        let answer = try await send(method, path, body)
        XCTAssertEqual(answer.status, status, "\(method) \(path): \(answer.body)")
        let object = try? JSONSerialization.jsonObject(with: Data(answer.body.utf8))
        if answer.status == 200, let started = (object as? [String: Any])?["session"] as? String { session = started }
        return object
    }

    /// Enrolls with a code the way the page would.
    func enroll(_ code: String, _ name: String = "Sam", _ password: String = "correct horse battery", device: String = "Phone") async throws {
        let answer = try await call(.post, "/api/devices", ["code": code, "name": name, "password": password, "device": device]) as? [String: Any]
        secret = try XCTUnwrap(answer?["secret"] as? String)
    }

    func signIn(_ name: String = "Sam", _ password: String = "correct horse battery", expect status: Int = 200) async throws {
        try await call(.post, "/api/session", ["name": name, "password": password], expect: status)
    }
}

final class DeviceAccessTests: HomeTestCase {
    private static let form: [String: Any] = ["on": true, "network": "tailscale", "address": Remote.address]

    private func withAccess(children: Bool = false, _ body: @escaping (Browser, HomeServer, FakeProvider, String) async throws -> Void) async throws {
        try await withHome(children: children) { owner, server, fake, provider in
            try await owner.call(.put, "/api/admin/access", Self.form)
            try await body(owner, server, fake, provider)
        }
    }

    private func code(_ browser: Browser, for person: String? = nil) async throws -> String {
        let made = try await browser.object(.post, "/api/devices/code", person.map { ["person": $0] } ?? [:])
        let link = try XCTUnwrap(made["link"] as? String)
        XCTAssertTrue(link.hasPrefix(Remote.address + "/#device="))
        return String(link.split(separator: "=", maxSplits: 1)[1])
    }

    private func device(_ browser: Browser, _ server: HomeServer, _ label: String = "Phone", name: String = "Sam", password: String = "correct horse battery") async throws -> Remote {
        let device = Remote(server)
        try await device.enroll(try await code(browser), name, password, device: label)
        return device
    }

    // MARK: Off

    func testItIsOffUntilTheOwnerTurnsItOn() async throws {
        try await withHome { owner, server, _, _ in
            let remote = Remote(server)
            try await remote.call(.get, "/", expect: 403)
            let before = try await owner.object(.get, "/api/admin/access")
            XCTAssertEqual(before["on"] as? Bool, false)
            XCTAssertEqual((before["networks"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["tailscale", "other"])
            try await owner.call(.post, "/api/devices/code", [:], expect: 400)
            try await owner.call(.put, "/api/admin/access", ["on": true], expect: 400)
            try await owner.call(.put, "/api/admin/access", Self.form)
            try await remote.call(.get, "/")

            let phone = try await self.device(owner, server)
            try await phone.call(.get, "/api/chats")
            // The proxy may still run. Home's own switch is enough.
            try await owner.call(.put, "/api/admin/access", ["on": false])
            try await phone.call(.get, "/", expect: 403)
            try await phone.call(.get, "/api/chats", expect: 403)
            try await owner.call(.get, "/api/chats")

            // On again, the device is still known, but its session ended.
            try await owner.call(.put, "/api/admin/access", ["on": true])
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.signIn()
            try await phone.call(.get, "/api/chats")
        }
    }

    // MARK: The door

    func testOnlyTheSavedAddressIsAnswered() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server)
            for name in ["evil.example", "home.example.ts.net.evil.example", "xhome.example.ts.net", "example.ts.net", "home.example.ts.net:8443",
                         "home.example.ts.net.", "home.example.ts.net@127.0.0.1", ""] {
                phone.authority = name
                try await phone.call(.get, "/api/state", expect: 403)
            }
            phone.authority = "HOME.example.ts.net"
            try await phone.call(.get, "/api/chats")
            phone.authority = "home.example.ts.net"
            for origin in [nil, "https://evil.example", "http://home.example.ts.net", "http://127.0.0.1", Remote.address + ".evil.example"] {
                phone.origin = origin
                try await phone.call(.post, "/api/facts", ["title": "Planted", "text": "Planted"], expect: 403)
            }
            let files = try await owner.files()
            XCTAssertEqual(files, [:])
        }
    }

    func testAPublicRequestIsRefused() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server)
            phone.extra[.init("Tailscale-Funnel-Request")!] = "?1"
            try await phone.call(.get, "/", expect: 403)
            try await phone.call(.get, "/api/chats", expect: 403)
        }
    }

    /// The network says who someone is there. Home doesn't listen, because any program on the Mac could say the same.
    func testNamesFromTheNetworkMeanNothing() async throws {
        try await withAccess { _, server, _, _ in
            let stranger = Remote(server)
            for name in ["Tailscale-User-Login", "Tailscale-User-Name", "X-Forwarded-User", "X-Forwarded-For"] { stranger.extra[.init(name)!] = "Sam" }
            stranger.extra[.init("X-Forwarded-Host")!] = "127.0.0.1"
            try await stranger.call(.get, "/api/chats", expect: 401)
            let state = try await stranger.call(.get, "/api/state") as? [String: Any]
            XCTAssertNil(state?["account"])
            XCTAssertEqual(state?["needsDevice"] as? Bool, true)
        }
    }

    /// Every address of the server, tried by the owner on an enrolled device. A new one stays on the Mac until it is listed.
    func testWhatOtherDevicesReach() async throws {
        let all = Set(AccessTests.routes.map(\.name))
        XCTAssertEqual(DeviceAccess.reachable.filter { $0.contains("/api/") }.subtracting(all), [], "These no longer exist.")
        let onlyOnTheMac = all.subtracting(DeviceAccess.reachable)
        XCTAssertEqual(onlyOnTheMac, [
            "GET /api/presence/:challenge", "POST /api/setup", "POST /api/join", "POST /api/join/check", "POST /api/restore",
            "PUT /api/admin/features", "POST /api/recovery/use", "GET /api/recovery", "POST /api/recovery", "GET /api/backup", "POST /api/backup", "POST /api/backup/code",
            "POST /api/admin/providers", "PATCH /api/admin/providers/:id", "DELETE /api/admin/providers/:id",
            // It can make macOS ask someone at the Mac.
            "POST /api/admin/voice",
            "GET /api/admin/access", "PUT /api/admin/access", "POST /api/devices/code",
            // The health report is for someone at the Mac.
            "GET /api/diagnostics",
            // These would write files on the Mac or read another app's data there.
            "GET /api/backup/plan", "PUT /api/backup/plan", "DELETE /api/backup/plan", "POST /api/backup/plan/run",
            "GET /api/migration", "POST /api/migration/contents", "POST /api/migration/preview", "POST /api/migration/import",
            "POST /api/migration/schedules/:id",
            // These came after the list was made. The page for other devices (#44) decides which of them it needs.
            "GET /api/rules", "GET /api/admin/people/:id/rules", "PATCH /api/admin/people/:id/rules",
            "PUT /api/admin/providers/:id/children", "DELETE /api/admin/providers/:id/children",
            "GET /api/admin/children", "PUT /api/admin/people/:id/more-time", "POST /api/rules/more-time",
            "POST /api/chat-files", "DELETE /api/chat-files/:id",
            "PUT /api/admin/children/guide", "GET /api/admin/children/guide", "GET /api/admin/people/:id/chats",
            "GET /api/admin/people/:id/chats/:chat", "GET /api/admin/people/:id/questions", "PUT /api/admin/people/:id/questions/:question",
            "GET /api/notices", "POST /api/notices/opened", "PUT /api/folders",
            "GET /api/connections", "POST /api/connections/:id/link", "DELETE /api/connections/:id/link", "GET /api/connections/:id/tools/:tool",
            "PUT /api/admin/connections/:id", "GET /api/admin/connections", "POST /api/admin/connections", "POST /api/admin/connections/check", "DELETE /api/admin/connections/:id",
            "GET /api/templates", "POST /api/templates", "PUT /api/templates/:id", "DELETE /api/templates/:id",
            "GET /api/memory", "PUT /api/memory", "PUT /api/memory/facts/:id",
            "GET /api/projects", "POST /api/projects", "PATCH /api/projects/:id", "DELETE /api/projects/:id", "PUT /api/projects/:id/settings",
            "POST /api/projects/:id/members", "PUT /api/projects/:id/members/:member", "DELETE /api/projects/:id/members/:member",
            "POST /api/projects/:id/collections", "PATCH /api/projects/:id/collections/:collection", "DELETE /api/projects/:id/collections/:collection",
            "GET /api/tasks", "POST /api/tasks", "PATCH /api/tasks/:id", "DELETE /api/tasks/:id", "POST /api/tasks/preview",
            "POST /api/tasks/:id/approval", "DELETE /api/tasks/:id/approval", "POST /api/task-runs/:id/cancel", "POST /api/task-runs/:id/retry"
        ])
        try await withAccess { owner, server, _, provider in
            let phone = try await self.device(owner, server), stranger = Remote(server)
            // A phone asks for these by itself, without the device's secret.
            for path in ["/", "/app.js", "/style.css", "/manifest.webmanifest", "/icon-180.png", "/icon-192.png", "/icon-512.png"] {
                let answer = try await stranger.send(.get, path)
                XCTAssertEqual(answer.status, 200, path)
            }
            for route in AccessTests.routes {
                let form = route.method == .get || route.method == .delete ? nil : route.form
                // The real provider, so a change that got through would show.
                let path = route.path(provider)
                if onlyOnTheMac.contains(route.name) {
                    let answer = try await phone.send(route.method, path, form)
                    XCTAssertEqual(answer.status, 403, route.name)
                    XCTAssertTrue(answer.body.contains("only be done on the Mac"), route.name)
                } else if !["/api/state", "/api/devices"].contains(route.path) {
                    try await stranger.call(route.method, path, form, expect: 401)
                }
            }
            try await phone.call(.get, "/api/chats")
            for path in ["/api//chats", "/api/chats/", "/API/chats", "/api/backup/", "/api/%62ackup"] {
                let answer = try await phone.send(.get, path)
                XCTAssertEqual(answer.status, 403, path)
            }
            XCTAssertEqual(try server.store.providers().map(\.name), ["Fake"])
            XCTAssertFalse(phone.received.contains(secret))
        }
    }

    // MARK: Enrolling

    func testACodeWorksOnceForItsPersonAndForTenMinutes() async throws {
        try await withAccess { owner, server, _, _ in
            let devices = try XCTUnwrap(server.devices), sam = try XCTUnwrap(try server.store.account(named: "Sam")).account.id
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let used = try await self.code(owner)
            try await Remote(server).enroll(used, device: "First")
            let replaced = try await self.code(owner), kims = try await self.code(kim)
            let expired = try devices.makeCode(for: sam, now: Date(timeIntervalSinceNow: -DeviceAccess.codeLifetime - 1)).code
            var answers: Set<String> = []
            for (code, name, password) in [(used, "Sam", "correct horse battery"), (replaced, "Sam", "correct horse battery"), (expired, "Sam", "correct horse battery"),
                                           ("made up", "Sam", "correct horse battery"), (kims, "Sam", "correct horse battery"), (kims, "Kim", "wrong password"), (kims, "Nobody", "a family password")] {
                let answer = try await Remote(server).send(.post, "/api/devices", ["code": code, "name": name, "password": password, "device": "Extra"])
                XCTAssertEqual(answer.status, 403)
                answers.insert(answer.body)
            }
            XCTAssertEqual(answers.count, 1, "the answer must not say what was wrong")
            XCTAssertEqual(try devices.devices().map(\.name), ["First"])
            // Mistakes don't use up the code.
            try await Remote(server).enroll(kims, "Kim", "a family password", device: "Second")
            XCTAssertEqual(try devices.devices().map(\.name), ["First", "Second"])
        }
    }

    func testOneCodeFromManyBrowsersEnrollsOneDevice() async throws {
        try await withAccess { owner, server, _, _ in
            let code = try await self.code(owner), devices = try XCTUnwrap(server.devices)
            let made = await withTaskGroup(of: Bool.self) { group in
                for number in 0..<8 { group.addTask { (try? devices.enroll(code: code, name: "Device \(number)")) != nil } }
                return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
            }
            XCTAssertEqual(made, 1)
            XCTAssertEqual(try devices.devices().count, 1)
        }
    }

    /// Without a code a stranger on the network can neither guess a password nor make its owner wait.
    func testAStrangerCannotGuessOrLockAnyoneOut() async throws {
        try await withAccess { owner, server, _, _ in
            let stranger = Remote(server)
            var answers: Set<String> = []
            for name in ["Sam", "Nobody"] {
                for _ in 0..<6 {
                    let answer = try await stranger.send(.post, "/api/session", ["name": name, "password": "correct horse battery"])
                    answers.insert(answer.body)
                 }
                for _ in 0..<6 { try await stranger.call(.post, "/api/devices", ["code": "guess", "name": name, "password": "wrong password", "device": "X"], expect: 403) }
            }
            XCTAssertEqual(answers.count, 1)
            try await Browser(owner.client).call(.post, "/api/session", ["name": "Sam", "password": "correct horse battery"])
            // With a code the guesses count.
            let code = try await self.code(owner)
            for _ in 0..<5 { try await stranger.call(.post, "/api/devices", ["code": code, "name": "Sam", "password": "wrong password", "device": "X"], expect: 403) }
            try await stranger.call(.post, "/api/devices", ["code": code, "name": "Sam", "password": "correct horse battery", "device": "X"], expect: 429)
        }
    }

    func testAnAdminMakesACodeForAMember() async throws {
        try await withAccess { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            let people = try await owner.people(), id = try XCTUnwrap(people["Kim"]?["id"] as? String), sam = try XCTUnwrap(people["Sam"]?["id"] as? String)
            try await kim.call(.post, "/api/devices/code", ["person": sam], expect: 403)
            try await owner.call(.post, "/api/devices/code", ["person": UUID().uuidString], expect: 403)
            let tablet = Remote(server)
            try await tablet.enroll(try await self.code(owner, for: id), "Kim", "a family password", device: "Tablet")
            let account = try await tablet.call(.get, "/api/state") as? [String: Any]
            XCTAssertEqual((account?["account"] as? [String: Any])?["name"] as? String, "Kim")
        }
    }

    // MARK: Taking access away

    func testASessionNeedsItsOwnDevice() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server), tablet = try await self.device(owner, server, "Tablet"), thief = Remote(server)
            thief.session = phone.session
            try await thief.call(.get, "/api/chats", expect: 401)
            thief.secret = tablet.secret
            try await thief.call(.get, "/api/chats", expect: 401)
            // Nor does it work on the Mac, and the Mac's own session doesn't work elsewhere.
            let local = Browser(owner.client)
            local.session = phone.session
            try await local.call(.get, "/api/chats", expect: 401)
            thief.session = owner.session
            thief.secret = phone.secret
            try await thief.call(.get, "/api/chats", expect: 401)
            try await phone.call(.get, "/api/chats")
        }
    }

    func testRemovingADeviceEndsItAtOnceAndNothingElse() async throws {
        try await withAccess { owner, server, fake, provider in
            let phone = try await self.device(owner, server), tablet = try await self.device(owner, server, "Tablet")
            func ask(_ device: Remote) async throws -> String {
                let chat = try await device.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"]) as? [String: Any]
                return try XCTUnwrap(chat?["id"] as? String)
            }
            let first = try await ask(phone), second = try await ask(tablet)
            let answer = try await tablet.call(.get, "/api/devices"), list = try XCTUnwrap(answer as? [[String: Any]])
            XCTAssertEqual(list.map { $0["isThis"] as? Bool }, [false, true])
            let lost = try XCTUnwrap((list[0]["device"] as? [String: Any])?["id"] as? String)
            // From the other device, because the Mac may be far away.
            try await tablet.call(.delete, "/api/devices/\(lost)", expect: 204)
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.signIn(expect: 401)
            let stopped = try await owner.finishedReply(in: first)
            XCTAssertEqual(stopped["state"] as? String, "stopped")
            await fake.release()
            let finished = try await owner.finishedReply(in: second)
            XCTAssertEqual(finished["state"] as? String, "done")
            try await tablet.call(.get, "/api/chats")
            try await owner.call(.get, "/api/chats")
            try await tablet.call(.delete, "/api/devices/\(lost)", expect: 404)
        }
    }

    func testAPersonsDevicesGoWithTheirAccess() async throws {
        try await withAccess { owner, server, _, _ in
            let kim = Browser(owner.client), devices = try XCTUnwrap(server.devices)
            try await kim.join(try await owner.invite("Kim"))
            let phone = try await self.device(owner, server), kims = Remote(server)
            try await kims.enroll(try await self.code(kim), "Kim", "a family password", device: "Kim’s phone")
            let unused = try await self.code(kim)
            // A member sees and removes only their own.
            let seen = try await kims.call(.get, "/api/devices") as? [[String: Any]]
            XCTAssertEqual(seen?.count, 1)
            let sams = try XCTUnwrap(try devices.devices().first { $0.name == "Phone" }).id
            try await kims.call(.delete, "/api/devices/\(sams)", expect: 404)

            let id = try await owner.people()["Kim"]?["id"] as? String ?? ""
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": false])
            try await kims.call(.get, "/api/chats", expect: 401)
            XCTAssertEqual(try devices.devices().map(\.name), ["Phone"])
            try await owner.call(.patch, "/api/admin/people/\(id)", ["access": true])
            try await kims.signIn("Kim", "a family password", expect: 401)
            try await Remote(server).call(.post, "/api/devices", ["code": unused, "name": "Kim", "password": "a family password", "device": "X"], expect: 403)
            try await phone.call(.get, "/api/chats")
        }
    }

    /// Other devices are for adults only. Someone who becomes a child loses theirs, also a reply that is still arriving.
    func testAChildHasNoDevices() async throws {
        try await withAccess(children: true) { owner, server, fake, provider in
            let kim = Browser(owner.client), robin = Browser(owner.client), devices = try XCTUnwrap(server.devices)
            try await kim.join(try await owner.invite("Kim"))
            try await robin.join(try await owner.invite("Robin", role: "child"))
            let people = try await owner.people()
            let kims = try XCTUnwrap(people["Kim"]?["id"] as? String), robins = try XCTUnwrap(people["Robin"]?["id"] as? String)
            try await robin.call(.post, "/api/devices/code", [:], expect: 403)
            try await robin.call(.get, "/api/devices", expect: 403)
            try await owner.call(.post, "/api/devices/code", ["person": robins], expect: 403)

            let phone = try await self.device(kim, server, name: "Kim", password: "a family password"), unused = try await self.code(kim)
            let chat = try await phone.call(.post, "/api/messages", ["provider": provider, "model": "small", "text": "please wait"]) as? [String: Any]
            // A change before it is sent refuses it instead.
            for _ in 0..<250 where await fake.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try await owner.call(.patch, "/api/admin/people/\(kims)", ["role": "child"])
            XCTAssertEqual(try devices.devices(), [])
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.signIn("Kim", "a family password", expect: 401)
            try await Remote(server).call(.post, "/api/devices", ["code": unused, "name": "Kim", "password": "a family password", "device": "X"], expect: 403)
            let reply = try await kim.finishedReply(in: try XCTUnwrap(chat?["id"] as? String))
            XCTAssertEqual(reply["state"] as? String, "stopped")
            await fake.release()

            // Even a device or a code that an interruption left behind is worth nothing.
            let id = try XCTUnwrap(UUID(uuidString: kims)), left = try devices.enroll(code: try devices.makeCode(for: id).code, name: "Left")
            let old = Remote(server)
            old.secret = left.secret
            try await old.signIn("Kim", "a family password", expect: 401)
            let code = try devices.makeCode(for: id).code
            try await Remote(server).call(.post, "/api/devices", ["code": code, "name": "Kim", "password": "a family password", "device": "X"], expect: 403)
        }
    }

    func testANewPasswordEndsOtherSessionsButKeepsDevices() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server), tablet = try await self.device(owner, server, "Tablet")
            try await phone.call(.post, "/api/password", ["current": "correct horse battery", "new": "another long password"], expect: 204)
            try await phone.call(.get, "/api/chats")
            try await tablet.call(.get, "/api/chats", expect: 401)
            try await tablet.signIn("Sam", "another long password")
        }
    }

    // MARK: After a restart or an interruption

    /// What an open page on the owner's Mac does against a server that has just started on the same data.
    private func restarted(_ session: String?, _ phones: [Remote], _ body: @escaping (Browser, HomeServer, [Remote]) async throws -> Void) async throws {
        let server = try server()
        let back = phones.map { phone in
            let same = Remote(server)
            (same.session, same.secret) = (phone.session, phone.secret)
            return same
        }
        try await server.application().test(.router) { client in
            let owner = Browser(client)
            owner.session = session
            try await body(owner, server, back)
        }
    }

    private func withKim(children: Bool = false, _ body: @escaping (_ owner: Browser, _ kim: Browser, HomeServer, _ kimsID: UUID) async throws -> Void) async throws {
        try await withAccess(children: children) { owner, server, _, _ in
            let kim = Browser(owner.client)
            try await kim.join(try await owner.invite("Kim"))
            try await body(owner, kim, server, try XCTUnwrap(try server.store.account(named: "Kim")).account.id)
        }
    }

    func testADeviceRemovedWhileItWasAwayStaysRemovedAfterARestart() async throws {
        var phones: [Remote] = [], session: String?
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server), tablet = try await self.device(owner, server, "Tablet")
            let id = try XCTUnwrap(try server.devices.devices().first { $0.name == "Phone" }).id
            try await owner.call(.delete, "/api/devices/\(id)", expect: 204)
            (phones, session) = ([phone, tablet], owner.session)
        }
        try await restarted(session, phones) { owner, server, phones in
            let (phone, tablet) = (phones[0], phones[1]), old = phone.session
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.signIn(expect: 401)
            try await tablet.call(.get, "/api/chats")
            try await owner.call(.get, "/api/chats")
            // Enrolled again it is a new device, for which the old session means nothing.
            phone.secret = nil
            try await phone.enroll(try await self.code(owner))
            try await phone.call(.get, "/api/chats")
            phone.session = old
            try await phone.call(.get, "/api/chats", expect: 401)
        }
    }

    func testAPasswordReplacedWhileADeviceWasAwayEndsItsSession() async throws {
        var phones: [Remote] = [], session: String?
        try await withKim { owner, kim, server, id in
            let kims = try await self.device(kim, server, name: "Kim", password: "a family password"), sams = try await self.device(owner, server, "Tablet")
            try await Browser(owner.client).join(try await owner.passwordLink(for: id.uuidString), password: "a newer password")
            try await kim.call(.get, "/api/chats", expect: 401)
            (phones, session) = ([kims, sams], owner.session)
        }
        try await restarted(session, phones) { owner, _, phones in
            try await phones[0].call(.get, "/api/chats", expect: 401)
            try await phones[0].signIn("Kim", "a family password", expect: 401)
            try await phones[0].signIn("Kim", "a newer password")
            try await phones[0].call(.get, "/api/chats")
            try await phones[1].call(.get, "/api/chats")
            try await owner.call(.get, "/api/chats")
        }
    }

    func testASessionFollowsItsPersonsRoleThroughARestart() async throws {
        var phones: [Remote] = [], session: String?, kims = UUID()
        try await withKim { owner, kim, server, id in
            let phone = try await self.device(kim, server, name: "Kim", password: "a family password")
            try await phone.call(.get, "/api/admin/people", expect: 403)
            try await owner.call(.patch, "/api/admin/people/\(id)", ["role": "admin"])
            (phones, session, kims) = ([phone], owner.session, id)
        }
        try await restarted(session, phones) { owner, _, phones in
            try await phones[0].call(.get, "/api/admin/people")
            try await owner.call(.patch, "/api/admin/people/\(kims)", ["role": "member"])
            try await phones[0].call(.get, "/api/admin/people", expect: 403)
            try await phones[0].call(.get, "/api/chats")
        }
    }

    /// The change is saved, and then Home stops before the person's devices are removed.
    func testAnInterruptedChangeBringsNoDeviceBack() async throws {
        for change in ["access", "role"] {
            var phones: [Remote] = [], session: String?, kims = UUID()
            try await withKim(children: true) { owner, kim, server, id in
                let phone = try await self.device(kim, server, name: "Kim", password: "a family password"), tablet = try await self.device(owner, server, "Tablet")
                let sam = try XCTUnwrap(try server.store.account(named: "Sam")).account.id
                if change == "access" { try server.store.setAccess(false, of: id, by: sam) } else { try server.store.setRole(.child, of: id, by: sam) }
                (phones, session, kims) = ([phone, tablet], owner.session, id)
            }
            try await restarted(session, phones) { owner, server, phones in
                try await phones[0].call(.get, "/api/chats", expect: 401)
                try await owner.call(.patch, "/api/admin/people/\(kims)", change == "access" ? ["access": true] : ["role": "member"])
                try await phones[0].call(.get, "/api/chats", expect: 401)
                try await phones[0].signIn("Kim", "a family password", expect: 401)
                XCTAssertEqual(try server.devices.devices().map(\.name), ["Tablet"])
                try await phones[1].call(.get, "/api/chats")
            }
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Access is turned off, and then Home stops before the sessions are ended on its side.
    func testAnInterruptedSwitchOffBringsNoSessionBack() async throws {
        var phones: [Remote] = [], session: String?
        try await withAccess { owner, server, _, _ in
            phones = [try await self.device(owner, server)]
            session = owner.session
            var settings = try server.devices.settings()
            settings.on = false
            _ = try server.devices.save(settings)
        }
        try await restarted(session, phones) { owner, _, phones in
            try await owner.call(.put, "/api/admin/access", ["on": true])
            try await phones[0].call(.get, "/api/chats", expect: 401)
            try await phones[0].signIn()
            try await phones[0].call(.get, "/api/chats")
        }
    }

    /// Whoever has a lost phone knows its secret and its token, and so could work out what Home saves for them.
    func testADevicesSessionIsWorthNothingOnTheMac() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server)
            let caller = try XCTUnwrap(try server.devices.caller(try XCTUnwrap(phone.secret))).caller
            let local = Browser(owner.client)
            local.session = caller.bound(try XCTUnwrap(phone.session))
            XCTAssertNotNil(try server.store.account(session: local.session ?? ""))
            try await local.call(.get, "/api/chats", expect: 401)
            try await phone.call(.get, "/api/chats")
        }
    }

    // MARK: Switching and starting again

    func testAnotherNetworkStartsWithoutDevices() async throws {
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server), devices = try XCTUnwrap(server.devices)
            let unused = try await self.code(owner)
            try await owner.call(.put, "/api/admin/access", ["on": true, "network": "other"], expect: 400)
            try await phone.call(.get, "/api/chats")
            try await owner.call(.put, "/api/admin/access", ["on": true, "network": "other", "address": "https://home.private.test:8443/"])
            try await phone.call(.get, "/", expect: 403)
            phone.authority = "home.private.test:8443"
            phone.origin = "https://home.private.test:8443"
            try await phone.call(.get, "/")
            try await phone.call(.get, "/api/chats", expect: 401)
            try await phone.call(.post, "/api/devices", ["code": unused, "name": "Sam", "password": "correct horse battery", "device": "X"], expect: 403)
            XCTAssertEqual(try devices.devices(), [])
            let made = try await owner.object(.post, "/api/devices/code", [:]), link = try XCTUnwrap(made["link"] as? String)
            phone.secret = nil
            try await phone.enroll(String(link.split(separator: "=", maxSplits: 1)[1]))
            try await phone.call(.get, "/api/chats")
        }
    }

    /// The owner tries a phone in Stage while the real Home runs on the same Mac, and perhaps has access on too.
    func testStageAndTheRealHomeShareAMachineButNoDevice() async throws {
        let both = [HomeEdition(), HomeEdition(bundle: HomeEdition.stageBundle)], addresses = [Remote.address, Remote.address + ":8443"]
        let homes = try both.map { try HomeServer(folder: folder.appendingPathComponent($0.name), key: key, port: $0.port, edition: $0) }
        var phones: [Remote] = []
        for (index, server) in homes.enumerated() {
            try await server.application().test(.router) { client in
                let owner = Browser(client)
                try await self.setUp(owner, server)
                let view = try await owner.object(.get, "/api/admin/access")
                for network in try XCTUnwrap(view["networks"] as? [[String: Any]]) {
                    XCTAssertTrue((network["note"] as? String ?? "").contains("http://127.0.0.1:\(both[index].port)"), "the proxy has to lead to this one")
                }
                try await owner.call(.put, "/api/admin/access", ["on": true, "network": "tailscale", "address": addresses[index]])
                let made = try await owner.object(.post, "/api/devices/code", [:]), link = try XCTUnwrap(made["link"] as? String)
                XCTAssertTrue(link.hasPrefix(addresses[index] + "/#device="))
                let phone = Remote(server)
                phone.authority = String(addresses[index].dropFirst("https://".count))
                phone.origin = addresses[index]
                try await phone.enroll(String(link.split(separator: "=", maxSplits: 1)[1]))
                try await phone.call(.get, "/api/chats")
                phones.append(phone)
            }
        }
        for (phone, other) in [(phones[0], 1), (phones[1], 0)] {
            // A proxy that passes on to the wrong one.
            let lost = Remote(homes[other])
            (lost.authority, lost.origin, lost.secret, lost.session) = (phone.authority, phone.origin, phone.secret, phone.session)
            try await lost.call(.get, "/", expect: 403)
            // The right address with what the other one gave out.
            (lost.authority, lost.origin) = (phones[other].authority, phones[other].origin)
            try await lost.call(.get, "/api/chats", expect: 401)
        }
        // Turning Stage's off leaves the other on.
        _ = try homes[1].devices.save(DeviceAccess.Settings(on: false, network: "tailscale", address: addresses[1]))
        try await phones[1].call(.get, "/", expect: 403)
        try await phones[0].call(.get, "/api/chats")
    }

    func testSomeoneSpeaksOnAPhone() async throws {
        struct Reader: SpeechReader {
            func standing(in language: Locale) async -> SpeechStanding { .ready }
            func prepare(for language: Locale) async throws {}
            func text(from samples: [Int16], in language: Locale) async throws -> String { "What is a seal?" }
        }
        /// Everything the server sends until it closes the connection.
        final class Answer: ChannelInboundHandler, @unchecked Sendable {
            typealias InboundIn = ByteBuffer
            private let done: EventLoopPromise<String>
            private var text = ""
            init(_ done: EventLoopPromise<String>) { self.done = done }
            func channelRead(context: ChannelHandlerContext, data: NIOAny) { text += String(buffer: unwrapInboundIn(data)) }
            func channelInactive(context: ChannelHandlerContext) { done.succeed(text) }
        }
        // Over a real connection, as the network's proxy makes it, because Home watches it while it listens.
        let server = try HomeServer(folder: folder, key: key, port: 0)
        await server.useSpeech(Reader())
        try await server.application().test(.live) { client in
            let owner = Browser(client), port = try XCTUnwrap(client.port)
            try await owner.call(.post, "/api/setup", ["code": server.setupCode, "name": "Sam", "password": "correct horse battery"])
            try await owner.call(.put, "/api/admin/access", Self.form)
            let phone = try await self.device(owner, server), sound = Data(repeating: 1, count: VoiceDesk.rate * 2)
            let standing = try await phone.call(.get, "/api/voice?language=en-US") as? [String: Any]
            XCTAssertEqual(standing?["standing"] as? String, "ready")
            // The second has no device, as anyone else on the network.
            for (secret, status) in [(phone.secret ?? "", 200), ("made-up", 401)] {
                let head = "POST /api/voice/text?language=en-US HTTP/1.1\r\nHost: \(phone.authority)\r\nOrigin: \(Remote.address)\r\nContent-Type: application/octet-stream\r\nAuthorization: Bearer \(phone.session ?? "")\r\nX-Home-Device: \(secret)\r\nConnection: close\r\nContent-Length: \(sound.count)\r\n\r\n"
                let group = MultiThreadedEventLoopGroup.singleton, done = group.next().makePromise(of: String.self)
                let channel = try await ClientBootstrap(group: group).channelInitializer { $0.pipeline.addHandler(Answer(done)) }.connect(host: "localhost", port: port).get()
                try await channel.writeAndFlush(ByteBuffer(bytes: Data(head.utf8) + sound))
                let answer = try await done.futureResult.get()
                XCTAssertTrue(answer.hasPrefix("HTTP/1.1 \(status) "), answer)
                XCTAssertEqual(answer.contains("What is a seal?"), status == 200)
            }
        }
    }

    func testWhichAddressesCanBeSaved() throws {
        let tailscale = TailscaleNetwork(), other = OtherNetwork()
        XCTAssertEqual(try HouseholdNetworks.address(" HTTPS://Home.Example.ts.net:443/ ", on: tailscale), "https://home.example.ts.net")
        XCTAssertEqual(try HouseholdNetworks.address("https://home.example.ts.net:8443", on: tailscale), "https://home.example.ts.net:8443")
        XCTAssertEqual(try HouseholdNetworks.address("https://home.private.test:8443", on: other), "https://home.private.test:8443")
        for bad in ["", "home.example.ts.net", "http://home.example.ts.net", "https://home.example.ts.net/page", "https://home.example.ts.net?x", "https://sam@home.example.ts.net",
                    "https://*.example.ts.net", "https://example.ts.net", "https://home.example.ts.net.evil.example", "https://home..ts.net", "https://hóme.example.ts.net"] {
            XCTAssertThrowsError(try HouseholdNetworks.address(bad, on: tailscale), bad)
        }
        for bad in ["https://home.example.ts.net", "https://localhost", "https://home.localhost", "https://127.0.0.1", "https://192.168.1.4", "https://[::1]", "https://home", "https://home.test:0"] {
            XCTAssertThrowsError(try HouseholdNetworks.address(bad, on: other), bad)
        }
    }

    func testDevicesSurviveARestartButNotANewHome() async throws {
        var secret: String?, session: String?
        try await withAccess { owner, server, _, _ in
            let phone = try await self.device(owner, server)
            (secret, session) = (phone.secret, phone.session)
        }
        do {
            let phone = Remote(try server())
            (phone.secret, phone.session) = (secret, session)
            try await phone.call(.get, "/api/chats")
            XCTAssertNil(HomeStore.purpose(ofFile: DeviceAccess.file), "a backup must not carry devices")
        }
        // A home without an owner is new, whatever an earlier one left in the folder.
        try FileManager.default.removeItem(at: folder.appendingPathComponent(HomeStore.file))
        let fresh = try server()
        XCTAssertEqual(try fresh.devices.devices(), [])
        XCTAssertEqual(try fresh.devices.settings(), DeviceAccess.Settings())
    }

    func testNothingSecretIsSavedOrLogged() async throws {
        try await withAccess { owner, server, _, _ in
            let code = try await self.code(owner), phone = Remote(server)
            try await phone.enroll(code)
            let events = try await owner.call(.get, "/api/admin/activity")
            let log = String(describing: events as Any)
            XCTAssertTrue(log.contains("deviceAdded") && log.contains("devicesOn"))
            let devices = try await owner.call(.get, "/api/devices")
            for text in [log, String(describing: devices as Any)] {
                for word in [code, phone.secret ?? "", phone.session ?? ""] { XCTAssertFalse(text.contains(word)) }
            }
            for name in try FileManager.default.contentsOfDirectory(atPath: self.folder.path) {
                let bytes = (try? Data(contentsOf: self.folder.appendingPathComponent(name))) ?? Data()
                for word in [code, phone.secret ?? "", phone.session ?? "", "Phone"] { XCTAssertNil(bytes.range(of: Data(word.utf8)), name) }
            }
        }
    }
}
