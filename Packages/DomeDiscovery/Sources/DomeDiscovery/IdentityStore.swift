import Foundation
import Security
import DomeProtocol

/// Where the per-install client identity is kept.
public protocol IdentityStore: Sendable {
    /// The saved identity, or nil when none has been saved (or it cannot be read).
    func load() -> ClientIdentity?
    func save(_ identity: ClientIdentity) throws
}

extension IdentityStore {
    /// The saved identity, or a newly generated one that is saved first.
    public func loadOrCreate(deviceName: String) throws -> ClientIdentity {
        if let existing = load() { return existing }
        let identity = ClientIdentity.generate(deviceName: deviceName)
        try save(identity)
        return identity
    }
}

public enum IdentityStoreError: Error, Sendable, Equatable {
    case keychain(status: Int32)
    case encoding
}

/// Keeps the identity as a generic-password keychain item (JSON), readable after the
/// first unlock so a background reconnect can use it.
public struct KeychainIdentityStore: IdentityStore {
    public var service: String
    public var account: String

    public init(service: String = "dome-pilot.client-identity", account: String = "default") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() -> ClientIdentity? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ClientIdentity.self, from: data)
    }

    public func save(_ identity: ClientIdentity) throws {
        guard let data = try? JSONEncoder().encode(identity) else { throw IdentityStoreError.encoding }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw IdentityStoreError.keychain(status: status) }
        var add = baseQuery
        for (key, value) in attributes { add[key] = value }
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw IdentityStoreError.keychain(status: added) }
    }

    /// Removes the item. Not finding one is not an error.
    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw IdentityStoreError.keychain(status: status)
        }
    }
}

/// An identity store that forgets everything when the process ends. For tests, previews and the demo.
public final class InMemoryIdentityStore: IdentityStore, @unchecked Sendable {
    private let lock = NSLock()
    private var identity: ClientIdentity?

    public init(_ identity: ClientIdentity? = nil) {
        self.identity = identity
    }

    public func load() -> ClientIdentity? {
        lock.lock(); defer { lock.unlock() }
        return identity
    }

    public func save(_ identity: ClientIdentity) throws {
        lock.lock(); self.identity = identity; lock.unlock()
    }
}
