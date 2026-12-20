import Crypto
import CryptoExtras
import Foundation

/// Supplies the key that seals private fields at rest.
///
/// On iPhone the key lives in the Keychain with device-only accessibility, so it is not
/// in the database file, its backups or any export. Tests use `EphemeralKeyProvider`.
public protocol KeyProvider {
    func fieldKey() throws -> SymmetricKey
}

public struct EphemeralKeyProvider: KeyProvider {
    private let key: SymmetricKey
    public init(key: SymmetricKey = SymmetricKey(size: .bits256)) { self.key = key }
    public func fieldKey() throws -> SymmetricKey { key }
}

/// AES-GCM sealing of small records. The record type is bound as authenticated data,
/// so a sealed serial cannot be swapped into another table.
struct FieldSealer {
    let key: SymmetricKey

    func seal<T: Encodable>(_ value: T, context: String) throws -> Data {
        let plain = try JSONEncoder.canonical.encode(value)
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data(context.utf8))
        guard let combined = box.combined else { throw StoreError.sealingFailed }
        return combined
    }

    func open<T: Decodable>(_ type: T.Type, from data: Data, context: String) throws -> T {
        let box = try AES.GCM.SealedBox(combined: data)
        let plain = try AES.GCM.open(box, using: key, authenticating: Data(context.utf8))
        return try JSONDecoder.canonical.decode(type, from: plain)
    }
}

/// Passphrase protection for private backups.
public struct BackupKeyDerivation: Codable, Hashable, Sendable {
    public let algorithm: String
    public let salt: Data
    public let rounds: Int
    public let blockSize: Int
    public let parallelism: Int

    /// scrypt with N = 2^15, r = 8, p = 1: about 32 MiB and a fraction of a second on a phone.
    public static func fresh() -> BackupKeyDerivation {
        var salt = Data(count: 16)
        for i in 0..<16 { salt[i] = UInt8.random(in: 0...255) }
        return BackupKeyDerivation(algorithm: "scrypt", salt: salt, rounds: 1 << 15, blockSize: 8, parallelism: 1)
    }

    func key(passphrase: String) throws -> SymmetricKey {
        guard algorithm == "scrypt" else { throw StoreError.unsupportedBackup("key derivation \(algorithm)") }
        return try KDF.Scrypt.deriveKey(
            from: Data(passphrase.utf8), salt: salt, outputByteCount: 32,
            rounds: rounds, blockSize: blockSize, parallelism: parallelism
        )
    }
}

enum Hashing {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension JSONEncoder {
    static var canonical: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        e.dataEncodingStrategy = .base64
        return e
    }
}

extension JSONDecoder {
    static var canonical: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        d.dataDecodingStrategy = .base64
        return d
    }
}
