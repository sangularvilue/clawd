#if canImport(Security)
import Crypto
import Foundation
import Security

/// The field key in the Keychain, readable after first unlock and never migrated to
/// another device: a device backup restored elsewhere cannot open private fields, which
/// is why a private backup carries them under a passphrase instead.
public final class KeychainKeyProvider: KeyProvider {
    public struct KeychainError: Error, CustomStringConvertible {
        public let status: OSStatus
        public var description: String { "Keychain error \(status)" }
    }

    private let service: String
    private let account: String
    private var cached: SymmetricKey?
    private let lock = NSLock()

    public init(service: String = "Centroid", account: String = "field-key-v1") {
        self.service = service
        self.account = account
    }

    public func fieldKey() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if let data = try read() {
            let key = SymmetricKey(data: data)
            cached = key
            return key
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try read() {
            let key = SymmetricKey(data: existing)
            cached = key
            return key
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        cached = key
        return key
    }

    private func read() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return data
    }
}
#endif
