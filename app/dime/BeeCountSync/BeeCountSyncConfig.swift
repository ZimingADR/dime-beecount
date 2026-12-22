//
//  BeeCountSyncConfig.swift
//  dime
//
//  Non-sensitive preferences and sync cursor state for self-hosted sync.
//

import Foundation

final class BeeCountSyncConfig {
    static let shared = BeeCountSyncConfig()

    private enum Keys {
        static let enabled = DataController.beeCountSyncEnabledKey
        static let baseURL = "beeCountSync.baseURL"
        static let ledgerId = "beeCountSync.selectedLedgerId"
        static let ledgerName = "beeCountSync.selectedLedgerName"
        static let mainAccountSyncId = "beeCountSync.mainAccountSyncId"
        static let pullCursor = "beeCountSync.pullCursor"
        static let hasCompletedInitialSync = "beeCountSync.hasCompletedInitialSync"
        static let lastSyncedAt = "beeCountSync.lastSyncedAt"
        static let wifiOnlyAttachments = "beeCountSync.wifiOnlyAttachments"
        static let autoAttachScannedReceipts = ReceiptScanner.autoAttachKey
    }

    private let defaults: UserDefaults
    private let mirrorStandard: Bool

    init(defaults: UserDefaults = AppStorageDefaults.shared, mirrorStandard: Bool = true) {
        self.defaults = defaults
        self.mirrorStandard = mirrorStandard && (defaults !== UserDefaults.standard)
    }

    var isEnabled: Bool {
        get {
            if let value = defaults.object(forKey: Keys.enabled) as? Bool {
                return value
            }
            return UserDefaults.standard.bool(forKey: Keys.enabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.enabled)
            if mirrorStandard {
                UserDefaults.standard.set(newValue, forKey: Keys.enabled)
            }
            if newValue {
                // Mutually exclusive with iCloud Sync.
                defaults.set(false, forKey: DataController.iCloudSyncEnabledKey)
                if mirrorStandard {
                    UserDefaults.standard.set(false, forKey: DataController.iCloudSyncEnabledKey)
                }
            }
        }
    }

    var baseURL: String {
        get { defaults.string(forKey: Keys.baseURL) ?? "" }
        set { defaults.set(Self.normalizedBaseURL(newValue), forKey: Keys.baseURL) }
    }

    var selectedLedgerId: String? {
        get { defaults.string(forKey: Keys.ledgerId) }
        set { defaults.set(newValue, forKey: Keys.ledgerId) }
    }

    var selectedLedgerName: String? {
        get { defaults.string(forKey: Keys.ledgerName) }
        set { defaults.set(newValue, forKey: Keys.ledgerName) }
    }

    var mainAccountSyncId: String? {
        get { defaults.string(forKey: Keys.mainAccountSyncId) }
        set { defaults.set(newValue, forKey: Keys.mainAccountSyncId) }
    }

    var pullCursor: Int64 {
        get { Int64(defaults.integer(forKey: Keys.pullCursor)) }
        set { defaults.set(Int(newValue), forKey: Keys.pullCursor) }
    }

    var hasCompletedInitialSync: Bool {
        get { defaults.bool(forKey: Keys.hasCompletedInitialSync) }
        set { defaults.set(newValue, forKey: Keys.hasCompletedInitialSync) }
    }

    var lastSyncedAt: Date? {
        get { defaults.object(forKey: Keys.lastSyncedAt) as? Date }
        set { defaults.set(newValue, forKey: Keys.lastSyncedAt) }
    }

    var wifiOnlyAttachments: Bool {
        get { defaults.bool(forKey: Keys.wifiOnlyAttachments) }
        set { defaults.set(newValue, forKey: Keys.wifiOnlyAttachments) }
    }

    var autoAttachScannedReceipts: Bool {
        get { defaults.object(forKey: Keys.autoAttachScannedReceipts) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.autoAttachScannedReceipts) }
    }

    func resetCursorForFullResync() {
        pullCursor = 0
        hasCompletedInitialSync = false
    }

    static func normalizedBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    static func validatedBaseURL(_ raw: String) -> URL? {
        let normalized = normalizedBaseURL(raw)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}
