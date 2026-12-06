import Foundation
import Security

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Stores `Credentials` as JSON in a generic-password keychain item, shared via a keychain access group
/// so the widget and App Intents can read it (readable after first unlock, i.e. while the device is locked).
public struct KeychainCredentialStore: CredentialStore {
    public static let service = "de.jb23.sauna.bridge"
    public static let account = "device"
    static let teamPrefix = "QTL44NY26P."

    private let accessGroup: String?

    public init(accessGroup: String?) {
        self.accessGroup = accessGroup
    }

    /// Store in the shared group `<TeamID>.de.jb23.sauna.shared`.
    public static func shared() -> KeychainCredentialStore {
        KeychainCredentialStore(accessGroup: teamPrefix + SaunaConfig.keychainGroupSuffix)
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func load() -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        default:
            throw KeychainError(status: updateStatus)
        }
    }

    public func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
