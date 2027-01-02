import Foundation
import HomeServer

/// Stands in for the Keychain. Everything in it is made up, and it is gone when the process ends.
package final class MadeUpSecrets: ConnectionSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: Data] = [:]
    private var locked = false

    package init() {}

    package var all: [String: Data] { lock.withLock { held } }
    /// Makes it refuse, as a locked Keychain does.
    package var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }

    private struct Locked: Error {}
    private func open<T>(_ body: () -> T) throws -> T { try lock.withLock { if locked { throw Locked() }; return body() } }

    package func read(_ reference: String) throws -> Data? { try open { held[reference] } }
    package func save(_ secret: Data, for reference: String) throws { try open { held[reference] = secret } }
    package func remove(_ reference: String) throws { try open { held[reference] = nil } }
}
