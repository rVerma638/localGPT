import CryptoKit
import Foundation

/// A prototype of connecting a person's YouTube, tried only against a made-up Google. No app contains it: that takes a
/// client ID from Google, a page for the consent and the checks in #155. `docs/connections.md` says what is left.
enum GoogleConnection {
    /// Reads playlists and the channel's name. It can't change anything, and gives no email address.
    static let scope = "https://www.googleapis.com/auth/youtube.readonly"
    static let tool = "playlists.read"

    struct Addresses: Sendable {
        var consent = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        var token = URL(string: "https://oauth2.googleapis.com/token")!
        var revoke = URL(string: "https://oauth2.googleapis.com/revoke")!
        var api = URL(string: "https://www.googleapis.com/youtube/v3")!
    }

    /// What Google gives whoever registers Home with it. It names the app, not a person.
    struct Client: Sendable {
        let id: String
        /// Google may give one to an app on a computer too. It doesn't treat it as a secret there.
        var secret: String?
        /// Where the browser goes after the consent. An app on a computer has to use its own address.
        let redirect: URL
    }

    /// Shows the person Google's page and gives back where the browser was sent afterwards.
    typealias Consent = @Sendable (_ page: URL) async throws -> URL

    static func connector(_ client: Client, at addresses: Addresses = Addresses(), destinations: ConnectorDestinations, consent: @escaping Consent) -> Connector {
        let google = Google(client: client, addresses: addresses, destinations: destinations)
        return Connector(id: "youtube", name: "YouTube", scopes: [tool], adapter: YouTube(google: google), signIn: SignIn(google: google, consent: consent))
    }

    /// What the Keychain keeps. Access tokens last about an hour and stay in memory.
    fileprivate struct Saved: Codable {
        let refresh: String
        /// The channel's ID, to notice when two links use one account.
        let account: String

        init(_ data: Data) throws {
            guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else { throw ConnectorFailure.revoked }
            self = saved
        }

        init(refresh: String, account: String) { (self.refresh, self.account) = (refresh, account) }
    }

    static let declined = HomeError.busy("Google says that you didn’t allow this, so nothing was connected.")
    static let partly = HomeError.busy("Home needs to see your YouTube playlists for this. That wasn’t allowed, so nothing was connected.")

    // MARK: Signing in

    private struct SignIn: ConnectorSignIn {
        let google: Google
        let consent: Consent

        func link(for person: UUID) async throws -> (token: Data, accountLabel: String) {
            // Both are new each time. The state ties the answer to this attempt, and only who knows the verifier can use the code.
            let state = Data.random(32).token, verifier = Data.random(48).token
            let code = try Self.code(in: try await consent(google.page(state: state, verifier: verifier)), state: state, redirect: google.client.redirect)
            let (refresh, access) = try await google.exchange(code, verifier: verifier)
            // If this fails, Google goes on listing Home for the account. Ending that here could end another link to it.
            let channel = try await google.channel(access)
            return (try JSONEncoder().encode(Saved(refresh: refresh, account: channel.id)), channel.title)
        }

        private static func code(in answer: URL, state: String, redirect: URL) throws -> String {
            guard let parts = URLComponents(url: answer, resolvingAgainstBaseURL: false), parts.scheme == redirect.scheme, parts.host == redirect.host,
                  parts.port == redirect.port, parts.path == redirect.path else { throw ConnectorFailure.unusable }
            func value(_ name: String) -> String? {
                let found = (parts.queryItems ?? []).filter { $0.name == name }
                return found.count == 1 ? found[0].value : nil
            }
            guard let given = value("state"), SymmetricKey(data: Data(given.utf8)) == SymmetricKey(data: Data(state.utf8)) else { throw ConnectorFailure.unusable }
            if value("error") != nil { throw declined }
            guard let code = value("code"), !code.isEmpty else { throw ConnectorFailure.unusable }
            return code
        }

        func forget(_ token: Data, others: [Data]) async {
            guard let saved = try? Saved(token) else { return }
            await google.drop(saved.refresh)
            // Google ends everything that Home has for the account, not just this token.
            guard !others.contains(where: { (try? Saved($0))?.account == saved.account }) else { return }
            await google.revoke(saved.refresh)
        }
    }

    // MARK: Reading

    private struct YouTube: ConnectorAdapter {
        let google: Google

        func tools() async throws -> [ConnectorTool] { [ConnectorTool(name: tool, about: "Lists your YouTube playlists.", canAdd: true)] }

        func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] {
            guard tool == GoogleConnection.tool else { throw ConnectorFailure.unusable }
            return try await google.playlists(try Saved(token).refresh)
        }
    }

    /// Everything that talks to Google.
    private actor Google {
        nonisolated let client: Client
        private nonisolated let addresses: Addresses
        private nonisolated let destinations: ConnectorDestinations
        private var access: [String: (token: String, ends: Date)] = [:]

        private static let pages = 4

        init(client: Client, addresses: Addresses, destinations: ConnectorDestinations) {
            (self.client, self.addresses, self.destinations) = (client, addresses, destinations)
        }

        nonisolated func page(state: String, verifier: String) -> URL {
            addresses.consent.appending(queryItems: [
                URLQueryItem(name: "client_id", value: client.id), URLQueryItem(name: "redirect_uri", value: client.redirect.absoluteString),
                URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "scope", value: scope), URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: Data(SHA256.hash(data: Data(verifier.utf8))).token), URLQueryItem(name: "code_challenge_method", value: "S256")
            ])
        }

        private nonisolated func to(_ address: URL) -> ConnectorTransport { ConnectorTransport(address: address, destinations: destinations) }

        // MARK: Tokens

        private struct Tokens: Decodable {
            let access_token: String
            let expires_in: Int
            let refresh_token: String?
            let scope: String?
        }

        private struct Refusal: Decodable { let error: String }

        private func ask(_ fields: [String: String]) async throws -> Tokens {
            var fields = fields
            fields["client_id"] = client.id
            fields["client_secret"] = client.secret
            let (status, body) = try await to(addresses.token).answer("POST", headers: ["Content-Type": "application/x-www-form-urlencoded"], body: Self.form(fields), token: nil)
            if status == 200, let tokens = try? JSONDecoder().decode(Tokens.self, from: body) { return tokens }
            // The person took access away, or it ended. Nothing but connecting again helps.
            if status == 400, (try? JSONDecoder().decode(Refusal.self, from: body))?.error == "invalid_grant" { throw ConnectorFailure.revoked }
            throw status == 429 || status >= 500 ? ConnectorFailure.offline : .unusable
        }

        private static func form(_ fields: [String: String]) -> Data {
            let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return Data(fields.sorted { $0.key < $1.key }.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&").utf8)
        }

        func exchange(_ code: String, verifier: String) async throws -> (refresh: String, access: String) {
            let tokens = try await ask(["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": client.redirect.absoluteString])
            // People can untick single permissions on Google's page.
            guard (tokens.scope ?? "").split(separator: " ").contains(Substring(scope)) else { throw partly }
            guard let refresh = tokens.refresh_token else { throw ConnectorFailure.unusable }
            keep(tokens, for: refresh)
            return (refresh, tokens.access_token)
        }

        private func keep(_ tokens: Tokens, for refresh: String) {
            // A little early, so it doesn't end on the way.
            access[refresh] = (tokens.access_token, Date(timeIntervalSinceNow: TimeInterval(tokens.expires_in - 60)))
        }

        func drop(_ refresh: String) { access[refresh] = nil }

        private func current(_ refresh: String) async throws -> String {
            if let known = access[refresh], known.ends > Date() { return known.token }
            let tokens = try await ask(["grant_type": "refresh_token", "refresh_token": refresh])
            keep(tokens, for: refresh)
            return tokens.access_token
        }

        /// Google answers soon or not at all. Home no longer has the token, so there is nothing to try again with.
        func revoke(_ refresh: String) async {
            _ = try? await to(addresses.revoke).answer("POST", headers: ["Content-Type": "application/x-www-form-urlencoded"], body: Self.form(["token": refresh]), token: nil)
        }

        // MARK: YouTube

        private struct Problem: Decodable {
            struct Error: Decodable {
                struct Reason: Decodable { let reason: String? }
                let errors: [Reason]?
            }
            let error: Error
        }

        private func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String], access: String) async throws -> T {
            let (status, body) = try await to(addresses.api).answer("GET", path, query: query, headers: ["Accept": "application/json"], token: access)
            switch status {
            case 200:
                guard let answer = try? JSONDecoder().decode(type, from: body) else { throw ConnectorFailure.unusable }
                return answer
            case 401: throw ConnectorFailure.revoked
            case 403:
                // The day's or the minute's allowance, which all of the household shares, is used up.
                let reasons = (try? JSONDecoder().decode(Problem.self, from: body))?.error.errors?.compactMap(\.reason) ?? []
                throw reasons.contains { ["quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded", "userRateLimitExceeded"].contains($0) } ? ConnectorFailure.offline : .unusable
            case 429, 500...: throw ConnectorFailure.offline
            default: throw ConnectorFailure.unusable
            }
        }

        private struct Channels: Decodable {
            struct Item: Decodable {
                struct Snippet: Decodable { let title: String }
                let id: String
                let snippet: Snippet
            }
            let items: [Item]?
        }

        func channel(_ access: String) async throws -> (id: String, title: String) {
            guard let own = try await get(Channels.self, "channels", ["part": "snippet", "mine": "true"], access: access).items?.first else {
                throw HomeError.busy("This Google account has no YouTube channel, so it has no playlists to show.")
            }
            let title = OutsideText.clean(own.snippet.title, limit: 60)
            return (own.id, title.isEmpty ? "YouTube" : title)
        }

        private struct Playlists: Decodable {
            struct Item: Decodable {
                struct Snippet: Decodable { let title: String }
                struct Details: Decodable { let itemCount: Int }
                let id: String
                let snippet: Snippet
                let contentDetails: Details?
            }
            let items: [Item]?
            let nextPageToken: String?
        }

        func playlists(_ refresh: String) async throws -> [ConnectorEntry] {
            let token = try await current(refresh)
            do { return try await playlists(access: token) } catch ConnectorFailure.revoked {
                // An access token can end before its time. Asking for a new one shows whether the person's access did.
                if access[refresh]?.token == token { access[refresh] = nil }
                return try await playlists(access: try await current(refresh))
            }
        }

        private func playlists(access: String) async throws -> [ConnectorEntry] {
            var found: [ConnectorEntry] = [], page: String?
            for _ in 0..<Self.pages {
                var query = ["part": "snippet,contentDetails", "mine": "true", "maxResults": "50"]
                query["pageToken"] = page
                let answer = try await get(Playlists.self, "playlists", query, access: access)
                found += (answer.items ?? []).map { item in
                    ConnectorEntry(id: item.id, title: item.snippet.title, items: item.contentDetails.map { ["\($0.itemCount) \($0.itemCount == 1 ? "video" : "videos")"] } ?? [])
                }
                page = answer.nextPageToken
                if page == nil { break }
            }
            return found
        }
    }
}
