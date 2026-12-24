import CommonCrypto
import CryptoKit
import Foundation

/// A salted, deliberately slow password hash (PBKDF2 with HMAC-SHA256).
struct PasswordHash: Equatable {
    static let lengths = 10...256
    static let rounds = 600_000

    let salt: Data
    let digest: Data
    let rounds: Int

    init(salt: Data, digest: Data, rounds: Int) {
        self.salt = salt
        self.digest = digest
        self.rounds = rounds
    }

    init(_ password: String) throws {
        salt = Data.random(16)
        rounds = Self.rounds
        digest = try Self.derive(password, salt: salt, rounds: rounds)
    }

    func matches(_ password: String) throws -> Bool {
        let candidate = SymmetricKey(data: try Self.derive(password, salt: salt, rounds: rounds))
        return candidate == SymmetricKey(data: digest)
    }

    private static func derive(_ password: String, salt: Data, rounds: Int) throws -> Data {
        // One spelling per password, however the keyboard composed its accents.
        let bytes = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var output = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeBytes { secret in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 secret.bindMemory(to: CChar.self).baseAddress, bytes.count,
                                 Array(salt), salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                 &output, output.count)
        }
        guard status == kCCSuccess else { throw HomeError.storage }
        return Data(output)
    }
}

extension Data {
    static func random(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    /// Text that is safe in a link or a header.
    var token: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
