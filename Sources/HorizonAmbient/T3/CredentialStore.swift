import Foundation
import Security

/// Where T3 sign-ins are kept. A seam so tests never touch the real keychain.
public protocol CredentialStore: Sendable {
    /// Empty when nothing was saved. Throws when the store cannot be read, so a locked keychain
    /// is never mistaken for an empty one and written over.
    func load() throws -> [T3Credential]
    func save(_ credentials: [T3Credential]) throws
}

/// Tokens live in the Keychain and nowhere else, never synchronised to other devices.
public struct KeychainCredentialStore: CredentialStore {
    public struct Failure: Error, Equatable { public let status: OSStatus }

    private let service: String
    private let account = "machines"

    public init(service: String = "app.horizon.t3") { self.service = service }

    public func load() throws -> [T3Credential] {
        var result: CFTypeRef?
        let status = perform { query in
            SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        }
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode([T3Credential].self, from: data)
    }

    public func save(_ credentials: [T3Credential]) throws {
        let data = try JSONEncoder().encode(credentials)
        let status = perform { query in
            var attributes: [CFString: Any] = [kSecValueData: data]
            // Only the data protection keychain understands accessibility classes.
            if query[kSecUseDataProtectionKeychain] != nil { attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// The data protection keychain needs a signed app with entitlements. A development build has
    /// none, and falls back to the login keychain, which also stays on this Mac.
    private func perform(_ operation: ([CFString: Any]) -> OSStatus) -> OSStatus {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecAttrSynchronizable: false, kSecUseDataProtectionKeychain: true,
        ]
        let status = operation(query)
        guard status == errSecMissingEntitlement else { return status }
        query[kSecUseDataProtectionKeychain] = nil
        return operation(query)
    }
}
