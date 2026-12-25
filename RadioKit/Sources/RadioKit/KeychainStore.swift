import Foundation
import Security

/// Where tokens are kept.
public protocol SecretStore: Sendable {
    func read(_ key: String) -> Data?
    /// nil deletes the item.
    func write(_ key: String, _ data: Data?) throws
}

public struct KeychainError: LocalizedError, Equatable {
    public let status: OSStatus

    public init(status: OSStatus) { self.status = status }

    public var errorDescription: String? { "The Keychain refused to store the sign-in (status \(status))." }
}

/// Generic-password items, readable after the first unlock, never synced to iCloud and never moved to another device
/// by a backup.
public struct KeychainStore: SecretStore {
    private let service: String

    public init(service: String = "com.bugracelenk.leonidaradio") { self.service = service }

    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func attributes(_ key: String, _ data: Data) -> [String: Any] {
        query(key).merging([
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { _, new in new }
    }

    public func read(_ key: String) -> Data? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    public func write(_ key: String, _ data: Data?) throws {
        guard let data else {
            let status = SecItemDelete(query(key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        // updated in place, so a failed write leaves the previous item
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query(key) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(attributes(key, data) as CFDictionary, nil) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

/// For tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    public init() {}

    public func read(_ key: String) -> Data? { lock.withLock { items[key] } }

    public func write(_ key: String, _ data: Data?) throws { lock.withLock { items[key] = data } }
}
