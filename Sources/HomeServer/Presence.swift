import CryptoKit
import Foundation

/// How the app on the Mac finds the home server when it runs as a separate background process.
public struct HomePresence: Codable, Equatable, Sendable {
    public let needsSetup: Bool
    /// Which build of the app the server came from.
    public let build: String
    /// Shows that the answer comes from a server holding this home's key, not from another program on the port.
    let proof: Data

    init(needsSetup: Bool, build: String, challenge: String, key: SymmetricKey) {
        self.needsSetup = needsSetup
        self.build = build
        proof = Data(HMAC<SHA256>.authenticationCode(for: Self.message(needsSetup, build, challenge), using: key))
    }

    private static func message(_ needsSetup: Bool, _ build: String, _ challenge: String) -> Data {
        Data("\(challenge)\n\(needsSetup)\n\(build)".utf8)
    }

    func isGenuine(_ challenge: String, key: SymmetricKey) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Self.message(needsSetup, build, challenge), using: key)
    }

    static func proofKey(_ main: Data) -> SymmetricKey { derive(main, "presence") }

    static func derive(_ main: Data, _ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: main), info: Data("localGPT/home/v1/\(purpose)".utf8),
                               outputByteCount: 32)
    }

    /// Nil when nothing answers, or when what answers does not hold the key.
    public static func find(key: Data, port: Int = HomeServer.defaultPort) async -> HomePresence? {
        let challenge = Data.random(24).token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/presence/\(challenge)"),
              let (data, _) = try? await session.data(from: url), data.count < 4096,
              let found = try? JSONDecoder().decode(HomePresence.self, from: data),
              found.isGenuine(challenge, key: proofKey(key)) else { return nil }
        return found
    }

    /// The page to open. Before setup it carries the setup code after `#`, which browsers do not send or log.
    public func page(key: Data, port: Int = HomeServer.defaultPort) -> URL {
        HomeServer.page(needsSetup: needsSetup, code: HomeServer.setupCode(key), port: port)
    }
}

/// Allows one server at a time for a data folder. The system lets go of the lock when the process ends, however it ends.
final class FolderLock {
    private let file: Int32

    /// Waits a while, because one server may still be saving when the next one starts.
    init(_ folder: URL, patience: Duration = .seconds(15)) async throws {
        file = open(folder.appendingPathComponent("server.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw HomeError.storage }
        let end = ContinuousClock.now + patience
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            guard ContinuousClock.now < end else {
                close(file)
                throw HomeError.busy("Another copy of localGPT Home is already running.")
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch {
                close(file)
                throw error
            }
        }
    }

    deinit { close(file) }
}
