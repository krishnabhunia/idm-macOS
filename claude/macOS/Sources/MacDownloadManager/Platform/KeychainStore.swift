import DownloadCore
import Foundation
import Security

/// Keeps passwords in the login keychain, one generic password for each login.
///
/// It is the file-based keychain: the newer one needs an entitlement that ad hoc signed apps can't have.
struct KeychainStore: CredentialStore {
    var service = AppIdentity.bundleIdentifier

    private func attributes(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString]
    }

    func password(for id: UUID) throws -> String? {
        var query = attributes(id)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    func setPassword(_ password: String?, for id: UUID) throws {
        guard let password else {
            let status = SecItemDelete(attributes(id) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let data = Data(password.utf8)
        let status = SecItemUpdate(attributes(id) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        var item = attributes(id)
        item[kSecValueData] = data
        item[kSecAttrLabel] = AppIdentity.displayName
        try check(SecItemAdd(item as CFDictionary, nil))
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: text])
    }
}
