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

struct Playlist: Codable, Equatable {
    let id: String
    let title: String
    let items: [String]
}

enum ConnectorFailure: Error {
    /// The service no longer accepts the token.
    case revoked
    /// The service can't be reached.
    case offline
}

/// One outside service that people can connect their own account to. It only reads. It never learns who someone is in Home
/// beyond what `link` is given, and after that it knows an account only by its token.
protocol Connector: Sendable {
    /// Saved with each link, so it never changes.
    var id: String { get }
    var name: String { get }
    /// What a person allows when they connect.
    var scopes: [String] { get }
    func isOnline() async -> Bool
    /// Called only after the person has agreed.
    func link(for person: UUID) async throws -> (token: Data, accountLabel: String)
    func playlists(token: Data) async throws -> [Playlist]
}

/// Made-up playlists, different for each account. It uses no network and no real account.
struct ExamplePlaylists: Connector {
    let id = "example-playlists"
    let name = "Example playlists"
    let scopes = ["playlists.read"]

    func isOnline() async -> Bool { true }

    func link(for person: UUID) async throws -> (token: Data, accountLabel: String) {
        // The same person gets the same made-up account each time. The number can't be turned back into the person.
        let account = SHA256.hash(data: Data("example account \(person.uuidString)".utf8)).prefix(3).map { String(format: "%02X", $0) }.joined()
        return (Data("example.\(account).\(Data.random(32).token)".utf8), "Example account \(account)")
    }

    func playlists(token: Data) async throws -> [Playlist] {
        let parts = String(decoding: token, as: UTF8.self).split(separator: ".")
        guard parts.count == 3, parts[0] == "example" else { throw ConnectorFailure.revoked }
        return [Playlist(id: "\(parts[1])-1", title: "Morning songs of \(parts[1])", items: ["Made-up Sunrise", "The Invented Kettle"]),
                Playlist(id: "\(parts[1])-2", title: "Rainy day of \(parts[1])", items: ["Puddles That Never Were"])]
    }
}
