import ChatCore
import Foundation
import HomeServer

/// Tokens of personal connections, in the login Keychain beside the home's own key. Each has an item of its own.
struct ConnectionKeychain: ConnectionSecrets {
    private var keychain: LoginKeychain { LoginKeychain(service: HomeFiles.edition.keychainService + ".connections") }

    func read(_ reference: String) throws -> Data? { try keychain.read(reference) }
    func save(_ secret: Data, for reference: String) throws { try keychain.add(secret, for: reference) }
    func remove(_ reference: String) throws { try keychain.replace(nil, for: reference) }
}
