import Foundation
import Security

public enum SecretKey: String, Sendable, CaseIterable {
    case apiAdminKey = "api_admin_key"
    case apiInferenceKey = "api_inference_key"
    case huggingFaceToken = "hugging_face_token"
}

public actor SecretStore {
    public static let serviceName = "com.arturkowynia.mlxstation"

    private let baseDirectoryURL: URL
    private let useKeychain: Bool
    private let inMemory: Bool
    private var memoryStorage: [String: String] = [:]

    public init(
        baseDirectoryURL: URL? = nil,
        useKeychain: Bool = true,
        inMemory: Bool = false
    ) {
        self.baseDirectoryURL = baseDirectoryURL ?? DatabaseManager.defaultDirectoryURL
        self.useKeychain = useKeychain
        self.inMemory = inMemory
    }

    public func get(_ key: SecretKey) throws -> String? {
        if inMemory {
            return memoryStorage[key.rawValue]
        }

        if useKeychain {
            switch readFromKeychain(account: key.rawValue) {
            case .found(let value):
                return value
            case .notFound:
                return try readFromFallbackFile(account: key.rawValue)
            case .unavailable:
                return try readFromFallbackFile(account: key.rawValue)
            }
        }

        return try readFromFallbackFile(account: key.rawValue)
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let secret = trimmed, !secret.isEmpty else {
            try delete(key)
            return
        }

        if inMemory {
            memoryStorage[key.rawValue] = secret
            return
        }

        if useKeychain && writeToKeychain(value: secret, account: key.rawValue) {
            // Remove any stale fallback entry for this key if Keychain succeeded
            try? removeFromFallbackFile(account: key.rawValue)
            return
        }

        try writeToFallbackFile(value: secret, account: key.rawValue)
    }

    public func delete(_ key: SecretKey) throws {
        if inMemory {
            memoryStorage.removeValue(forKey: key.rawValue)
            return
        }

        if useKeychain {
            deleteFromKeychain(account: key.rawValue)
        }
        try removeFromFallbackFile(account: key.rawValue)
    }

    public static func generateSecureToken(prefix: String) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // Fallback CSPRNG entropy via UUIDs if SecRandomCopyBytes fails unexpectedly
            let fallback = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
            return "\(prefix)\(fallback)"
        }
        let encoded = Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(prefix)\(encoded)"
    }

    /// Constant-time string comparison preventing timing side-channel attacks on API tokens.
    public static func timingSafeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxLen = max(a.count, b.count)
        if maxLen == 0 {
            return a.count == b.count
        }
        var diff: UInt8 = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for i in 0..<maxLen {
            let byteA = i < a.count ? a[i] : 0
            let byteB = i < b.count ? b[i] : 0
            diff |= (byteA ^ byteB)
        }
        return diff == 0 && a.count == b.count
    }

    public static func maskedPreview(_ secret: String?) -> String? {
        guard let secret, !secret.isEmpty else { return nil }
        if secret.count <= 10 {
            return String(repeating: "*", count: max(4, secret.count))
        }
        let prefix = secret.prefix(8)
        let suffix = secret.suffix(4)
        return "\(prefix)...\(suffix)"
    }

    // MARK: - Keychain Operations

    private enum KeychainReadResult {
        case found(String)
        case notFound
        case unavailable
    }

    private func readFromKeychain(account: String) -> KeychainReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) {
            return .found(str)
        }
        if status == errSecItemNotFound {
            return .notFound
        }
        return .unavailable
    }

    private func writeToKeychain(value: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            return false
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        return addStatus == errSecSuccess
    }

    private func deleteFromKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Restricted 0600 Fallback File

    private var fallbackFileURL: URL {
        baseDirectoryURL.appendingPathComponent("secrets.json")
    }

    private func readFallbackDictionary() throws -> [String: String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fallbackFileURL.path) else {
            return [:]
        }
        let data = try Data(contentsOf: fallbackFileURL)
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func writeFallbackDictionary(_ dict: [String: String]) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: baseDirectoryURL.path) {
            try fm.createDirectory(
                at: baseDirectoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let data = try JSONEncoder().encode(dict)
        try data.write(to: fallbackFileURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fallbackFileURL.path)
    }

    private func readFromFallbackFile(account: String) throws -> String? {
        let dict = try readFallbackDictionary()
        return dict[account]
    }

    private func writeToFallbackFile(value: String, account: String) throws {
        var dict = try readFallbackDictionary()
        dict[account] = value
        try writeFallbackDictionary(dict)
    }

    private func removeFromFallbackFile(account: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fallbackFileURL.path) else { return }
        var dict = try readFallbackDictionary()
        dict.removeValue(forKey: account)
        if dict.isEmpty {
            try? fm.removeItem(at: fallbackFileURL)
        } else {
            try writeFallbackDictionary(dict)
        }
    }
}
