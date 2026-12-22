//
//  KeychainTokenStore.swift
//  dime
//
//  Credential storage for self-hosted sync tokens without custom Keychain
//  access groups so both regular sideloads and LiveContainer work cleanly.
//

import Foundation
import Security

protocol TokenStoring: AnyObject {
    var accessToken: String? { get set }
    var refreshToken: String? { get set }
    var userEmail: String? { get set }
    var userId: String? { get set }
    var deviceId: String { get }
    func clearSession()
}

final class KeychainTokenStore: TokenStoring {
    static let shared = KeychainTokenStore()

    private let service: String
    private let fallbackURL: URL
    private let lock = NSLock()

    private enum Key {
        static let accessToken = "access_token"
        static let refreshToken = "refresh_token"
        static let userEmail = "user_email"
        static let userId = "user_id"
        static let deviceId = "device_id"
    }

    init(
        service: String = "com.zimingadr.dime-beecount.sync",
        fallbackURL: URL? = nil
    ) {
        self.service = service
        self.fallbackURL = fallbackURL ?? AttachmentStoragePaths.syncDirectory().appendingPathComponent("credentials.fallback.json")
    }

    var accessToken: String? {
        get { read(Key.accessToken) }
        set { write(newValue, for: Key.accessToken) }
    }

    var refreshToken: String? {
        get { read(Key.refreshToken) }
        set { write(newValue, for: Key.refreshToken) }
    }

    var userEmail: String? {
        get { read(Key.userEmail) }
        set { write(newValue, for: Key.userEmail) }
    }

    var userId: String? {
        get { read(Key.userId) }
        set { write(newValue, for: Key.userId) }
    }

    var deviceId: String {
        if let existing = read(Key.deviceId), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        write(generated, for: Key.deviceId)
        return generated
    }

    func clearSession() {
        accessToken = nil
        refreshToken = nil
        userEmail = nil
        userId = nil
    }

    // MARK: - Keychain with LiveContainer Entitlement Fallback

    private func read(_ account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        }
        if status == errSecMissingEntitlement || status == errSecInteractionNotAllowed {
            return loadFallback()[account]
        }
        return loadFallback()[account]
    }

    private func write(_ value: String?, for account: String) {
        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else {
            SecItemDelete(query as CFDictionary)
            var dict = loadFallback()
            if dict.removeValue(forKey: account) != nil {
                saveFallback(dict)
            }
            return
        }

        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        if status != errSecSuccess {
            var dict = loadFallback()
            dict[account] = value
            saveFallback(dict)
        }
    }

    private func loadFallback() -> [String: String] {
        guard let data = try? Data(contentsOf: fallbackURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveFallback(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        try? FileManager.default.createDirectory(at: fallbackURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fallbackURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
