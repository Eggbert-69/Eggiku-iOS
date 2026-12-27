import Foundation
import Security

/// Where passwords and keys are kept. Never in settings, logs or backups.
protocol SecretStore {
    func read(_ name: String) -> String?
    /// Returns false if it couldn't be kept.
    func save(_ value: String?, _ name: String) -> Bool
}

/// The iPhone's own keychain. Entries stay on this iPhone.
struct KeychainSecrets: SecretStore {
    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.eggiku.phone", kSecAttrAccount: name]
    }

    func read(_ name: String) -> String? {
        var query = query(name)
        query[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ value: String?, _ name: String) -> Bool {
        let removed = SecItemDelete(query(name) as CFDictionary)
        guard let value else { return removed == errSecSuccess || removed == errSecItemNotFound }
        var query = query(name)
        query[kSecValueData] = Data(value.utf8)
        query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
}

/// For test builds and previews. Forgets everything when the app closes.
final class MemorySecrets: SecretStore {
    private var values: [String: String] = [:]
    func read(_ name: String) -> String? { values[name] }
    func save(_ value: String?, _ name: String) -> Bool {
        values[name] = value
        return true
    }
}

enum ServerAddress {
    /// Accepts "manga.example.com" or a full https address. Anything that isn't private and plain is refused.
    static func parse(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let parts = URLComponents(string: text.contains("://") ? text : "https://\(text)"),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path) else { return nil }
        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        clean.port = parts.port == 443 ? nil : parts.port
        return clean.url
    }
}
