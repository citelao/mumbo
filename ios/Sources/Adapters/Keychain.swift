import Foundation
import Security

struct KeychainError: Error {
    var status: OSStatus
}

/// Passwords in the iOS Keychain, by account name.
struct Keychain {
    var service: String

    /// Returns `nil` if there's no password for `account`.
    /// Throws `KeychainError` if the Keychain can't be read.
    func password(for account: String) throws -> String? {
        var query = item(account)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    /// Saves the password for `account`, replacing any old one. Pass `nil` to
    /// delete it.
    ///
    /// Throws `KeychainError` if it can't be saved or deleted. Previous
    /// versions may be gone.
    func setPassword(_ password: String?, for account: String) throws {
        // Replace rather than update, so there's only one path.
        let deleted = SecItemDelete(item(account) as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }

        guard let password else { return }
        var new = item(account)
        new[kSecValueData] = Data(password.utf8)
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }
}
