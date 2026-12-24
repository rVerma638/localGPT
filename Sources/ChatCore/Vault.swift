import CryptoKit
import Darwin
import Foundation
import Security

package enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case missingKey, invalidSecret, unreadable, changed, disk

    package var errorDescription: String? {
        switch self {
        case .keychain(errSecUserCanceled), .keychain(errSecAuthFailed):
            return "macOS denied Keychain access. Choose Try Again and approve the localGPT request to read your saved key."
        case .keychain(let status):
            return "Keychain access failed (\(status)). Unlock your login keychain and try again."
        case .missingKey:
            return "The original chat encryption key is missing. Restore the key before reopening your history."
        case .invalidSecret:
            return "The saved Keychain item is invalid. Check your login keychain."
        case .unreadable:
            return "Chat history could not be authenticated. Check the original key and encrypted file."
        case .changed:
            return "Chat history changed on disk. Reopen localGPT before saving."
        case .disk:
            return "Cannot access localGPT history. Check Application Support permissions and available space."
        }
    }
}

package protocol VaultSecrets {
    func read(_ account: String) throws -> Data?
    func add(_ data: Data, for account: String) throws
    func replace(_ data: Data?, for account: String) throws
}

package struct LoginKeychain: VaultSecrets {
    private let service: String

    package init(service: String = "localGPT.chat.v1") { self.service = service }

    // The ad hoc local build uses the macOS login keychain and its application ACL.
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    package func read(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        guard let data = result as? Data else { throw VaultError.invalidSecret }
        return data
    }

    package func add(_ data: Data, for account: String) throws {
        var item = query(account)
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    package func replace(_ data: Data?, for account: String) throws {
        let item = query(account) as CFDictionary
        guard let data else {
            let status = SecItemDelete(item)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw VaultError.keychain(status)
            }
            return
        }
        let fields = [kSecValueData as String: data]
        let status = SecItemUpdate(item, fields as CFDictionary)
        if status == errSecItemNotFound { return try add(data, for: account) }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}

/// One owner, one serialized caller. Only authenticated ciphertext reaches disk.
public final class Vault {
    private let file: URL
    private let secrets: VaultSecrets
    private let libraryFile: URL
    private var snapshot: SHA256.Digest?
    private let context = Data("localGPT/history/v1".utf8)

    public convenience init() throws {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { throw VaultError.disk }
        try self.init(folder: base.appendingPathComponent("localGPT", isDirectory: true),
                      secrets: LoginKeychain())
    }

    init(folder: URL, secrets: VaultSecrets) throws {
        self.secrets = secrets
        file = folder.appendingPathComponent("history.v1.enc")
        libraryFile = folder.appendingPathComponent("library.v1.db")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw VaultError.disk }
    }

    private func key(create: Bool) throws -> SymmetricKey {
        if let data = try secrets.read("history") {
            guard data.count == 32 else { throw VaultError.invalidSecret }
            return SymmetricKey(data: data)
        }
        guard create else { throw VaultError.missingKey }
        let key = SymmetricKey(size: .bits256)
        try secrets.add(key.withUnsafeBytes { Data($0) }, for: "history")
        return key
    }

    private var hasLibrary: Bool { FileManager.default.fileExists(atPath: libraryFile.path) }

    /// The knowledge library shares the history key's Keychain item through a separate derived key.
    /// Returns nil when no library exists and none should be created.
    public func library(create: Bool) throws -> Library? {
        let exists = hasLibrary
        guard exists || create else { return nil }
        let secret = try key(create: !exists && ciphertext() == nil)
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret,
                                             info: Data("localGPT/library/v1".utf8), outputByteCount: 32)
        let library = try Library(file: libraryFile, key: derived.withUnsafeBytes { Data($0) })
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: libraryFile.path)
        } catch { throw VaultError.disk }
        return library
    }

    private func ciphertext() throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw VaultError.disk }
    }

    public func load() throws -> Data? {
        snapshot = nil
        guard let bytes = try ciphertext() else { return nil }
        let secret = try key(create: false)
        do {
            let box = try AES.GCM.SealedBox(combined: bytes)
            let data = try AES.GCM.open(box, using: secret, authenticating: context)
            snapshot = SHA256.hash(data: bytes)
            return data
        } catch { throw VaultError.unreadable }
    }

    public func save(_ data: Data) throws {
        // Keep the snapshot comparison and write together if two app instances
        // race. A stale instance must not drop a newly armed schedule.
        let lock = file.deletingLastPathComponent().appendingPathComponent("history.writer")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw VaultError.disk }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw VaultError.disk }
        let existing = try ciphertext()
        guard existing.map({ SHA256.hash(data: $0) }) == snapshot else { throw VaultError.changed }
        let secret = try key(create: existing == nil && !hasLibrary)
        if let existing {
            // A Keychain item may have changed since load. Never overwrite on a wrong key.
            do {
                let previous = try AES.GCM.SealedBox(combined: existing)
                _ = try AES.GCM.open(previous, using: secret, authenticating: context)
            } catch { throw VaultError.unreadable }
        }
        do {
            guard let sealed = try AES.GCM.seal(data, using: secret, authenticating: context).combined
            else { throw VaultError.disk }
            try sealed.write(to: file, options: .atomic)
            snapshot = SHA256.hash(data: sealed)
        } catch { throw VaultError.disk }
    }

    public func nvidiaKey() throws -> String? {
        guard let data = try secrets.read("nvidia") else { return nil }
        guard let value = String(data: data, encoding: .utf8), Self.validNVIDIA(value) else {
            throw VaultError.invalidSecret
        }
        return value
    }

    private static func validNVIDIA(_ value: String) -> Bool {
        value.hasPrefix("nvapi-") && (26...4096).contains(value.utf8.count)
            && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    public func importNvidiaKey(_ key: String) throws {
        guard Self.validNVIDIA(key) else { throw VaultError.invalidSecret }
        if try nvidiaKey() == nil {
            try secrets.add(Data(key.utf8), for: "nvidia")
        }
        guard try nvidiaKey() == key else { throw VaultError.invalidSecret }
    }

    public func setNvidiaKey(_ key: String?) throws {
        let value = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !Self.validNVIDIA(value) { throw VaultError.invalidSecret }
        try secrets.replace(value.map { Data($0.utf8) }, for: "nvidia")
    }

    public func apiKey() throws -> String? {
        guard let data = try secrets.read("openai") else { return nil }
        guard let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw VaultError.invalidSecret
        }
        return value
    }

    public func setAPIKey(_ key: String?) throws {
        let value = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, value.hasPrefix("nvapi-") || value.isEmpty || value.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            throw VaultError.invalidSecret
        }
        try secrets.replace(value.map { Data($0.utf8) }, for: "openai")
    }
}
