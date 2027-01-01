import CryptoKit
import Foundation

/// Keeps the tokens of personal connections away from Home's own files. The app uses the Mac's Keychain.
/// A reference is random and says nothing about the person or the service.
public protocol ConnectionSecrets: Sendable {
    func read(_ reference: String) throws -> Data?
    func save(_ secret: Data, for reference: String) throws
    /// Removing one that isn't there is not a failure.
    func remove(_ reference: String) throws
}

/// Something a service can be asked for. Its words come from the service, so they are only ever shown.
struct ConnectorTool: Encodable, Equatable {
    let name: String
    let about: String
    /// Whether the owner may allow it: the service says that it only reads, and it needs no further details.
    let canAdd: Bool
    /// What a model would be told if the owner allows it in chats. Missing when Home can't offer it.
    var chat: ChatTool?
}

/// One thing that a service returned, such as a playlist with its songs.
struct ConnectorEntry: Codable, Equatable {
    let id: String
    let title: String
    let items: [String]
}

enum ConnectorFailure: Error {
    /// The service no longer accepts the token, or wants one.
    case revoked
    /// The service can't be reached, is too slow, or has trouble of its own.
    case offline
    /// It answered with something Home can't use, or tried to send Home elsewhere.
    case unusable
}

/// How Home talks to one kind of service. This is all that a new kind has to provide. It gets a token and never learns who
/// someone is, and it has no part in how people sign in, to Home or to the service.
///
/// What it returns is untrusted. `Connections` shortens and cleans it before it is kept or shown.
protocol ConnectorAdapter: Sendable {
    func isOnline() async -> Bool
    func tools() async throws -> [ConnectorTool]
    /// `Connections` has checked that the owner allowed this tool and that the person may use it.
    func read(_ tool: String, token: Data) async throws -> [ConnectorEntry]
    /// Uses a tool with the details that a model wrote. `Connections` has checked the same, and the person has agreed
    /// where that is needed. It is called once and never again, because the tool may have changed something.
    func use(_ tool: ChatTool, details: Data, token: Data) async throws -> ToolAnswer
}

extension ConnectorAdapter {
    func use(_ tool: ChatTool, details: Data, token: Data) async throws -> ToolAnswer { throw ConnectorFailure.unusable }
    func isOnline() async -> Bool { true }
}

/// How a person's own account is connected. Called only after they have agreed.
protocol ConnectorSignIn: Sendable {
    func link(for person: UUID) async throws -> (token: Data, accountLabel: String)
    /// Tells the service that Home is done with a token, when it can be told. Home has let go of it already, whatever happens
    /// here. `others` are the tokens of links that go on, which may be to the same account.
    func forget(_ token: Data, others: [Data]) async
}

extension ConnectorSignIn {
    func forget(_ token: Data, others: [Data]) async {}
}

struct Connector: Sendable {
    /// Saved with each link, so it never changes.
    let id: String
    let name: String
    /// The only tools that are ever asked for. They are what a person allows when they connect.
    let scopes: [String]
    let adapter: any ConnectorAdapter
    let signIn: any ConnectorSignIn
    /// What a model may use in chats. People allow these too when they connect.
    var chatTools: [ChatTool] = []
}

// MARK: The example

/// Made-up playlists, different for each account. It uses no network and no real account.
struct ExamplePlaylists: ConnectorAdapter {
    static let tool = "playlists.read"
    static let connector = Connector(id: "example-playlists", name: "Example playlists", scopes: [tool], adapter: ExamplePlaylists(), signIn: ExampleSignIn())

    func tools() async throws -> [ConnectorTool] { [ConnectorTool(name: Self.tool, about: "Lists made-up playlists.", canAdd: true)] }

    func read(_ tool: String, token: Data) async throws -> [ConnectorEntry] {
        guard let account = ExampleSignIn.account(token) else { throw ConnectorFailure.revoked }
        return [ConnectorEntry(id: "\(account)-1", title: "Morning songs of \(account)", items: ["Made-up Sunrise", "The Invented Kettle"]),
                ConnectorEntry(id: "\(account)-2", title: "Rainy day of \(account)", items: ["Puddles That Never Were"])]
    }
}

/// Connects everyone to a made-up account of their own.
struct ExampleSignIn: ConnectorSignIn {
    func link(for person: UUID) async throws -> (token: Data, accountLabel: String) {
        // The same person gets the same made-up account each time. The number can't be turned back into the person.
        let account = SHA256.hash(data: Data("example account \(person.uuidString)".utf8)).prefix(3).map { String(format: "%02X", $0) }.joined()
        return (Data("example.\(account).\(Data.random(32).token)".utf8), "Example account \(account)")
    }

    /// The made-up account that a token belongs to.
    static func account(_ token: Data) -> String? {
        let parts = String(decoding: token, as: UTF8.self).split(separator: ".")
        return parts.count == 3 && parts[0] == "example" ? String(parts[1]) : nil
    }
}

// MARK: Words from outside

/// Shortens and cleans text from a service: no line breaks, control characters or characters that turn the direction of
/// what follows.
enum OutsideText {
    static func clean(_ text: String, limit: Int) -> String {
        // The joiners stay, because emoji and some scripts need them.
        let kept = text.unicodeScalars.prefix(limit * 4).map { scalar -> Unicode.Scalar? in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return " "
            case .format: return ["\u{200C}", "\u{200D}"].contains(scalar) ? scalar : nil
            case .privateUse, .surrogate, .unassigned: return nil
            default: return scalar
            }
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: kept.compactMap { $0 })
        return String(String(view).trimmingCharacters(in: .whitespaces).prefix(limit))
    }

    static func clean(_ entries: [ConnectorEntry]) -> [ConnectorEntry] {
        entries.prefix(200).map { entry in
            ConnectorEntry(id: clean(entry.id, limit: 200), title: clean(entry.title, limit: 200), items: entry.items.prefix(200).map { clean($0, limit: 500) })
        }
    }

    /// The characters that MCP allows, so a name is safe in an address and a header.
    static func isToolName(_ name: String) -> Bool {
        (1...128).contains(name.utf8.count) && name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }
            && name.contains { $0 != "." }
    }
}
