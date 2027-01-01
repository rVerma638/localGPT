import CryptoKit
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import XCTest
@testable import HomeServer
@testable import HomeTestServer

/// A made-up Google on this Mac, as strict as the real one is about what matters here. Its accounts are `a` and `b`.
private actor MadeUpGoogle {
    enum Trouble { case none, quota, failed, strange }

    static let client = GoogleConnection.Client(id: "made-up-client", secret: "made-up-app", redirect: URL(string: "http://127.0.0.1:8888/made-up")!)

    /// Who is signed in to Google in the browser.
    var account = "a"
    /// What the person does on Google's page.
    var allows = true
    var scope = GoogleConnection.scope
    var changed: (@Sendable (URL) -> URL)?
    var trouble = Trouble.none
    var lasts = 3600
    private(set) var seen: [String] = []
    private(set) var pages: [[String: String]] = []
    private(set) var given: Set<String> = []
    private var number = 0
    private var codes: [String: (account: String, challenge: String)] = [:]
    private var refresh: [String: String] = [:]
    private var access: [String: String] = [:]

    func choose(_ account: String) { self.account = account }
    func set(allows: Bool = true, scope: String = GoogleConnection.scope, changed: (@Sendable (URL) -> URL)? = nil) { (self.allows, self.scope, self.changed) = (allows, scope, changed) }
    func set(_ trouble: Trouble) { self.trouble = trouble }
    func set(lasts: Int) { self.lasts = lasts }
    func forget() { seen = [] }
    func endAccess() { access = [:] }
    /// As when someone removes Home in their Google account, or Home asks for it: everything for the account ends.
    func end(_ account: String) {
        refresh = refresh.filter { $0.value != account }
        access = access.filter { $0.value != account }
    }
    func has(_ account: String) -> Bool { refresh.values.contains(account) }
    func count(_ path: String) -> Int { seen.filter { $0 == path }.count }

    private func new(_ kind: String) -> String {
        number += 1
        let one = "made-up-\(kind)-\(number)-\(UUID().uuidString)"
        given.insert(one)
        return one
    }

    /// The page where the person agrees. Gives where the browser goes next.
    func consent(_ page: URL) throws -> URL {
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        pages.append(query)
        var answer = [URLQueryItem(name: "state", value: query["state"])]
        if allows {
            let code = new("code")
            codes[code] = (account, query["code_challenge"] ?? "")
            answer.append(URLQueryItem(name: "code", value: code))
        } else { answer.append(URLQueryItem(name: "error", value: "access_denied")) }
        let url = try XCTUnwrap(URL(string: query["redirect_uri"] ?? "")).appending(queryItems: answer)
        return changed?(url) ?? url
    }

    private static func reply(_ object: Any, _ status: HTTPResponse.Status = .ok) throws -> Response {
        Response(status: status, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(bytes: try JSONSerialization.data(withJSONObject: object))))
    }

    private func token(_ form: [String: String]) throws -> Response {
        seen.append("/token")
        if trouble == .failed { return Response(status: .serviceUnavailable) }
        guard form["client_id"] == Self.client.id, form["client_secret"] == Self.client.secret else { return try Self.reply(["error": "invalid_client"], .unauthorized) }
        var answer: [String: Any] = ["expires_in": lasts, "token_type": "Bearer", "scope": "openid " + scope]
        let account: String
        switch form["grant_type"] {
        case "authorization_code":
            guard let code = codes.removeValue(forKey: form["code"] ?? ""), form["redirect_uri"] == Self.client.redirect.absoluteString,
                  Data(SHA256.hash(data: Data((form["code_verifier"] ?? "").utf8))).token == code.challenge else { return try Self.reply(["error": "invalid_grant"], .badRequest) }
            account = code.account
            let token = new("refresh")
            refresh[token] = account
            answer["refresh_token"] = token
        case "refresh_token":
            guard let known = refresh[form["refresh_token"] ?? ""] else { return try Self.reply(["error": "invalid_grant"], .badRequest) }
            account = known
        default: return try Self.reply(["error": "unsupported_grant_type"], .badRequest)
        }
        let token = new("access")
        access[token] = account
        answer["access_token"] = token
        return try Self.reply(answer)
    }

    private func revoke(_ form: [String: String]) -> Response {
        seen.append("/revoke")
        guard let account = refresh[form["token"] ?? ""] else { return Response(status: .badRequest) }
        end(account)
        return Response(status: .ok)
    }

    private func youtube(_ request: Request) throws -> Response {
        seen.append(request.uri.path)
        switch trouble {
        case .failed: return Response(status: .serviceUnavailable)
        case .quota: return try Self.reply(["error": ["code": 403, "errors": [["reason": "quotaExceeded", "domain": "youtube.quota"]]]], .forbidden)
        case .strange: return try Self.reply(["error": ["code": 403, "errors": [["reason": "insufficientPermissions"]]]], .forbidden)
        case .none: break
        }
        guard let token = request.headers[.authorization]?.dropFirst("Bearer ".count), let account = access[String(token)] else { return try Self.reply(["error": ["code": 401]], .unauthorized) }
        let query = request.uri.queryParameters
        guard query["mine"] == "true" else { return Response(status: .badRequest) }
        if request.uri.path.hasSuffix("/channels") {
            guard account != "none" else { return try Self.reply(["pageInfo": ["totalResults": 0]]) }
            return try Self.reply(["items": [["id": "channel-\(account)", "snippet": ["title": "Channel \(account)"]]]])
        }
        // Two pages.
        let second = query["pageToken"] == "more"
        var answer: [String: Any] = ["items": [["id": "\(account)-\(second ? 2 : 1)", "snippet": ["title": second ? "Songs of \(account)" : "Secret plans of \(account)"], "contentDetails": ["itemCount": second ? 1 : 12]]]]
        if !second { answer["nextPageToken"] = "more" }
        return try Self.reply(answer)
    }

    nonisolated func router() -> Router<BasicRequestContext> {
        let router = Router()
        func form(_ request: Request) async throws -> [String: String] {
            let text = String(buffer: try await request.body.collect(upTo: 100_000))
            guard request.headers[.contentType] == "application/x-www-form-urlencoded" else { return [:] }
            return Dictionary(uniqueKeysWithValues: (URLComponents(string: "x:?" + text)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        }
        router.post("/token") { request, _ in try await self.token(try await form(request)) }
        router.post("/revoke") { request, _ in await self.revoke(try await form(request)) }
        router.get("/youtube/v3/channels") { request, _ in try await self.youtube(request) }
        router.get("/youtube/v3/playlists") { request, _ in try await self.youtube(request) }
        return router
    }
}

/// The prototype for a person's YouTube, against a made-up Google.
final class GoogleConnectionTests: HomeTestCase {
    private let secrets = MadeUpSecrets()
    private let google = MadeUpGoogle()
    private static let link = "/api/connections/youtube/link", playlists = "/api/connections/youtube/tools/playlists.read"

    /// An owner, and Kim, with YouTube turned on and nobody connected.
    private func withGoogle(_ body: @escaping (HomeServer, _ owner: Browser, _ kim: Browser) async throws -> Void) async throws {
        try await Application(router: google.router()).test(.live) { outside in
            let port = try XCTUnwrap(outside.port), address = "http://localhost:\(port)", google = self.google
            let addresses = GoogleConnection.Addresses(consent: URL(string: address + "/consent")!, token: URL(string: address + "/token")!,
                                                       revoke: URL(string: address + "/revoke")!, api: URL(string: address + "/youtube/v3")!)
            let connector = GoogleConnection.connector(MadeUpGoogle.client, at: addresses, destinations: ConnectorDestinations { $0.host == "localhost" && $0.port == port }) { try await google.consent($0) }
            let server = try HomeServer(folder: self.folder, key: self.key, secrets: self.secrets, connectors: [connector])
            try await server.application().test(.router) { client in
                let owner = Browser(client), kim = Browser(client)
                try await self.setUp(owner, server)
                try await kim.join(try await owner.invite("Kim"))
                try await owner.call(.put, "/api/admin/connections/youtube", ["enabled": true])
                try await body(server, owner, kim)
            }
        }
    }

    private func connect(_ person: Browser, as account: String, expect: Int = 200) async throws {
        await google.choose(account)
        try await person.call(.post, Self.link, ["consent": true], expect: expect)
    }

    private func titles(_ person: Browser) async throws -> [String] {
        let reading = try await person.object(.get, Self.playlists)
        return (reading["entries"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
    }

    private func label(_ person: Browser) async throws -> String? {
        let view = try await person.object(.get, "/api/connections")
        return (view["connections"] as? [[String: Any]])?.first?["accountLabel"] as? String
    }

    private func refused(_ person: Browser, _ problem: HomeError, _ method: HTTPRequest.Method = .get, _ path: String = playlists, _ body: [String: Any]? = nil) async throws {
        let answer = try await person.call(method, path, body, expect: 409) as? [String: Any]
        XCTAssertEqual(answer?["error"] as? String, problem.localizedDescription)
    }

    /// Google is told after Home has answered.
    private func wait(_ what: String, until done: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(what)
    }

    func testEachPersonSeesOnlyTheirOwnPlaylists() async throws {
        try await withGoogle { server, owner, kim in
            try await self.connect(owner, as: "a")
            try await self.refused(kim, Connections.notLinked)
            try await self.connect(kim, as: "b")
            let mine = try await self.titles(owner), theirs = try await self.titles(kim)
            XCTAssertEqual(mine, ["Secret plans of a", "Songs of a"])
            XCTAssertEqual(theirs, ["Secret plans of b", "Songs of b"])
            let reading = try await kim.object(.get, Self.playlists)
            XCTAssertEqual((reading["entries"] as? [[String: Any]])?.map { $0["items"] as? [String] }, [["12 videos"], ["1 video"]])
            XCTAssertEqual(reading["accountLabel"] as? String, "Channel b")
            for name in ["of b", "Channel b", "channel-b"] { XCTAssertFalse(owner.received.contains(name), name) }
            for name in ["of a", "Channel a", "channel-a"] { XCTAssertFalse(kim.received.contains(name), name) }

            // No token is anywhere but in the Keychain, and only the lasting one is there.
            let given = await self.google.given, kept = self.secrets.all.values.map { String(decoding: $0, as: UTF8.self) }.joined()
            XCTAssertEqual(self.secrets.all.count, 2)
            let files = try FileManager.default.contentsOfDirectory(at: self.folder, includingPropertiesForKeys: nil).map { (try? Data(contentsOf: $0)) ?? Data() }
            for token in given {
                XCTAssertEqual(kept.contains(token), token.contains("refresh"), token)
                XCTAssertFalse((owner.received + kim.received).contains(token))
                XCTAssertFalse(files.contains { $0.range(of: Data(token.utf8)) != nil })
            }
            let saved = try server.connections.db.locked { try server.connections.db.rows("SELECT label || content FROM link") { $0.text(0) } }.joined()
            XCTAssertFalse(given.contains { saved.contains($0) })
        }
    }

    func testGooglesPageIsAskedForOneThingAndSafely() async throws {
        try await withGoogle { _, owner, kim in
            try await self.connect(owner, as: "a")
            try await self.connect(kim, as: "b")
            let pages = await self.google.pages
            for page in pages {
                XCTAssertEqual(page["scope"], "https://www.googleapis.com/auth/youtube.readonly")
                XCTAssertEqual([page["response_type"], page["code_challenge_method"], page["client_id"]], ["code", "S256", "made-up-client"])
                XCTAssertNil(page["client_secret"])
                XCTAssertGreaterThanOrEqual(page["state"]?.count ?? 0, 40)
                XCTAssertEqual(page["code_challenge"]?.count, 43)
            }
            XCTAssertEqual(Set(pages.flatMap { [$0["state"], $0["code_challenge"]] }).count, 4, "new for each attempt")
        }
    }

    func testNothingIsConnectedWithoutAFullYes() async throws {
        try await withGoogle { _, _, kim in
            func attempt(_ problem: HomeError) async throws {
                await self.google.forget()
                try await self.refused(kim, problem, .post, Self.link, ["consent": true])
                XCTAssertEqual(self.secrets.all.count, 0)
                let label = try await self.label(kim)
                XCTAssertNil(label)
            }
            await self.google.set(allows: false)
            try await attempt(GoogleConnection.declined)
            await self.google.set(scope: "https://www.googleapis.com/auth/youtube.readonly.other")
            try await attempt(GoogleConnection.partly)

            // Answers that don't belong to this attempt never get as far as Google.
            let wrong: [@Sendable (String) -> String] = [
                { $0.replacingOccurrences(of: "state=", with: "state=x") }, { $0.replacingOccurrences(of: "state=", with: "other=") }, { $0 + "&state=again" },
                { $0.replacingOccurrences(of: "code=", with: "other=") }, { $0 + "&code=again" }, { $0.replacingOccurrences(of: ":8888/", with: ":8889/") },
                { $0.replacingOccurrences(of: "127.0.0.1", with: "elsewhere.example") }, { $0.replacingOccurrences(of: "/made-up", with: "/other") }
            ]
            for change in wrong {
                await self.google.set(changed: { URL(string: change($0.absoluteString))! })
                try await attempt(Connections.unusable)
                let asked = await self.google.seen
                XCTAssertEqual(asked, [])
            }
            // A code from another attempt doesn't work with this one's verifier.
            let other = try await self.google.consent(URL(string: "http://localhost/?state=1&code_challenge=other&redirect_uri=http://127.0.0.1:8888/made-up")!)
            let code = try XCTUnwrap(URLComponents(url: other, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "code" }?.value)
            await self.google.set(changed: { page in
                var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)!
                parts.queryItems = parts.queryItems?.map { $0.name == "code" ? URLQueryItem(name: "code", value: code) : $0 }
                return parts.url!
            })
            try await attempt(Connections.refused)
            await self.google.set()
            try await self.connect(kim, as: "none", expect: 409)
            XCTAssertEqual(self.secrets.all.count, 0)
            try await self.connect(kim, as: "a")
            let label = try await self.label(kim)
            XCTAssertEqual(label, "Channel a")
        }
    }

    func testAnotherAccountTakesThePlaceOfTheFirst() async throws {
        try await withGoogle { _, _, kim in
            try await self.connect(kim, as: "a")
            _ = try await self.titles(kim)
            try await self.connect(kim, as: "b")
            XCTAssertEqual(self.secrets.all.count, 1)
            let titles = try await self.titles(kim), label = try await self.label(kim)
            XCTAssertEqual(titles, ["Secret plans of b", "Songs of b"])
            XCTAssertEqual(label, "Channel b")
            try await self.wait("Google isn't told that the first is over") { await !self.google.has("a") }
            let still = await self.google.has("b")
            XCTAssertTrue(still)
        }
    }

    func testAccessIsRenewedQuietly() async throws {
        try await withGoogle { _, _, kim in
            try await self.connect(kim, as: "a")
            await self.google.forget()
            _ = try await self.titles(kim)
            var asked = await self.google.count("/token")
            XCTAssertEqual(asked, 0, "the first one still works")
            // It ended early.
            await self.google.endAccess()
            var titles = try await self.titles(kim)
            XCTAssertEqual(titles.count, 2)
            asked = await self.google.count("/token")
            XCTAssertEqual(asked, 1)
            // Its time is over, so Home doesn't even try it.
            await self.google.set(lasts: 30)
            await self.google.endAccess()
            _ = try await self.titles(kim)
            await self.google.forget()
            titles = try await self.titles(kim)
            let seen = await self.google.seen
            XCTAssertEqual(seen, ["/token", "/youtube/v3/playlists", "/youtube/v3/playlists"])
            XCTAssertEqual(titles.count, 2)
        }
    }

    func testRemovingHomeAtGoogleEndsTheLink() async throws {
        try await withGoogle { _, owner, kim in
            try await self.connect(owner, as: "a")
            try await self.connect(kim, as: "b")
            _ = try await self.titles(kim)
            await self.google.end("b")
            try await self.refused(kim, Connections.refused)
            try await self.refused(kim, Connections.notLinked)
            XCTAssertEqual(self.secrets.all.count, 1)
            let mine = try await self.titles(owner)
            XCTAssertEqual(mine.count, 2)
        }
    }

    func testDisconnectingEndsItAtGoogleToo() async throws {
        try await withGoogle { _, _, kim in
            try await self.connect(kim, as: "a")
            try await kim.call(.delete, Self.link)
            XCTAssertEqual(self.secrets.all.count, 0)
            try await self.wait("Google isn't told") { await !self.google.has("a") }
            try await self.refused(kim, Connections.notLinked)
            // Google can't be reached: Home lets go all the same.
            try await self.connect(kim, as: "b")
            await self.google.set(.failed)
            try await kim.call(.delete, Self.link)
            XCTAssertEqual(self.secrets.all.count, 0)
        }
    }

    func testAnAccountThatIsStillInUseStaysConnected() async throws {
        try await withGoogle { _, owner, kim in
            try await self.connect(owner, as: "a")
            try await self.connect(kim, as: "a")
            // The same account again, in place of itself.
            try await self.connect(kim, as: "a")
            try await kim.call(.delete, Self.link)
            try await Task.sleep(for: .milliseconds(300))
            var told = await self.google.count("/revoke")
            XCTAssertEqual(told, 0, "it would end the owner's too")
            let mine = try await self.titles(owner)
            XCTAssertEqual(mine.count, 2)
            try await owner.call(.delete, Self.link)
            try await self.wait("the last one ends it") { await !self.google.has("a") }
            told = await self.google.count("/revoke")
            XCTAssertEqual(told, 1)
        }
    }

    func testWithoutAnAnswerTheLastOneIsShownForAMonth() async throws {
        try await withGoogle { server, owner, kim in
            try await self.connect(kim, as: "a")
            await self.google.set(.quota)
            try await self.refused(kim, Connections.offline)
            await self.google.set(.none)
            _ = try await self.titles(kim)
            for trouble in [MadeUpGoogle.Trouble.quota, .failed] {
                await self.google.set(trouble)
                let old = try await kim.object(.get, Self.playlists)
                XCTAssertEqual(old["current"] as? Bool, false)
                XCTAssertEqual((old["entries"] as? [Any])?.count, 2)
            }
            try await self.refused(owner, Connections.notLinked)
            // Another 403 is no outage.
            await self.google.set(.strange)
            try await self.refused(kim, Connections.unusable)
            await self.google.set(.failed)

            let person = try XCTUnwrap(try server.store.people().first { $0.name == "Kim" }?.id), connections = server.connections
            func kept() throws -> Int { try connections.db.locked { try connections.db.rows("SELECT count(*) FROM link WHERE content != ''") { $0.int(0) }.first ?? 0 } }
            let day: TimeInterval = 24 * 60 * 60
            try connections.forgetOld(now: Date(timeIntervalSinceNow: 29 * day))
            XCTAssertEqual(try kept(), 1)
            do {
                _ = try await connections.read("playlists.read", from: "youtube", for: person, now: Date(timeIntervalSinceNow: 31 * day))
                XCTFail("too old to show")
            } catch { XCTAssertEqual(error as? HomeError, Connections.offline) }
            try connections.forgetOld(now: Date(timeIntervalSinceNow: 31 * day))
            XCTAssertEqual(try kept(), 0)
            // The link itself goes on.
            await self.google.set(.none)
            let titles = try await self.titles(kim)
            XCTAssertEqual(titles.count, 2)
        }
    }

    func testTheAppsDontContainIt() async throws {
        let server = try server()
        for id in try await server.connections.list(for: UUID()).map(\.id) { XCTAssertNotEqual(id, "youtube") }
        // Even with it, Home goes only where it is allowed to.
        let connector = GoogleConnection.connector(MadeUpGoogle.client, destinations: .none) { _ in URL(string: "http://127.0.0.1:8888/made-up")! }
        do {
            _ = try await connector.adapter.read("playlists.read", token: Data(#"{"refresh":"made-up","account":"a"}"#.utf8))
            XCTFail("it asked Google")
        } catch { XCTAssertEqual(error as? ConnectorFailure, .unusable) }
    }
}
