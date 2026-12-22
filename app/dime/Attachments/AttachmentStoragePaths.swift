//
//  AttachmentStoragePaths.swift
//  dime
//
//  Shared writable directory and defaults resolution supporting both
//  standard App Group installs and LiveContainer sandboxes.
//

import Foundation

enum AppStorageDefaults {
    static let groupID = "group.com.rafaelsoh.dime"

    static var shared: UserDefaults {
        if let group = UserDefaults(suiteName: groupID) {
            return group
        }
        return .standard
    }
}

enum AttachmentStoragePaths {
    static let groupID = "group.com.rafaelsoh.dime"

    /// Writable root directory for attachments, outbox, and fallback Core Data files.
    static var storageRootURL: URL {
        let fm = FileManager.default
        if let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            let probe = groupURL.appendingPathComponent(".dime_att_probe_\(UUID().uuidString)")
            if (try? Data().write(to: probe, options: .atomic)) != nil {
                try? fm.removeItem(at: probe)
                return groupURL
            }
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let fallback = support.appendingPathComponent("dime-beecount", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static func attachmentsDirectory(under root: URL = storageRootURL) -> URL {
        let url = root.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func originalsDirectory(under root: URL = storageRootURL) -> URL {
        let url = attachmentsDirectory(under: root).appendingPathComponent("originals", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func thumbnailsDirectory(under root: URL = storageRootURL) -> URL {
        let url = attachmentsDirectory(under: root).appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func syncDirectory(under root: URL = storageRootURL) -> URL {
        let url = root.appendingPathComponent("BeeCountSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
