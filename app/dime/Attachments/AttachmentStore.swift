//
//  AttachmentStore.swift
//  dime
//
//  Disk-backed, SHA-256 deduplicated image attachment storage with in-memory NSCache.
//  Originals are kept at most 2048px on the longest side (JPEG 0.82),
//  thumbnails at most 320px (JPEG 0.75).
//

import CoreData
import CryptoKit
import Foundation
import UIKit

final class AttachmentStore {
    static let shared = AttachmentStore()

    static let maxOriginalDimension: CGFloat = 2048
    static let maxThumbnailDimension: CGFloat = 320
    static let originalJPEGQuality: CGFloat = 0.82
    static let thumbnailJPEGQuality: CGFloat = 0.75
    static let maxAttachmentsPerTransaction = 9

    struct StoredAsset: Equatable, Sendable {
        let sha256: String
        let localFilename: String
        let thumbnailFilename: String
        let byteSize: Int64
        let width: Int32
        let height: Int32
        let mimeType: String
    }

    enum StoreError: Error, LocalizedError {
        case encodingFailed
        case invalidImageData
        case missingLocalFile

        var errorDescription: String? {
            switch self {
            case .encodingFailed: return "Could not encode image data."
            case .invalidImageData: return "Invalid image data."
            case .missingLocalFile: return "Attachment file is missing on disk."
            }
        }
    }

    let rootURL: URL
    private let originalsURL: URL
    private let thumbnailsURL: URL
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let originalCache = NSCache<NSString, UIImage>()
    private let ioQueue = DispatchQueue(label: "com.zimingadr.dime.attachmentStore", qos: .utility)

    init(rootURL: URL = AttachmentStoragePaths.storageRootURL) {
        self.rootURL = rootURL
        self.originalsURL = AttachmentStoragePaths.originalsDirectory(under: rootURL)
        self.thumbnailsURL = AttachmentStoragePaths.thumbnailsDirectory(under: rootURL)
        thumbnailCache.countLimit = 180
        originalCache.countLimit = 12
    }

    // MARK: - Importing

    /// Normalizes orientation, downscales, computes SHA-256, and writes deduplicated JPEG files.
    func importImage(_ image: UIImage) async throws -> StoredAsset {
        try await Task.detached(priority: .userInitiated) { [self] in
            try self.storeImageSync(image)
        }.value
    }

    func storeImageSync(_ image: UIImage) throws -> StoredAsset {
        let normalizedOriginal = Self.downscaled(image, maxLongestSide: Self.maxOriginalDimension)
        guard let originalData = normalizedOriginal.jpegData(compressionQuality: Self.originalJPEGQuality) else {
            throw StoreError.encodingFailed
        }

        let sha = Self.sha256Hex(originalData)
        let localFilename = "\(sha).jpg"
        let thumbnailFilename = "\(sha).jpg"

        let origFileURL = originalsURL.appendingPathComponent(localFilename)
        let thumbFileURL = thumbnailsURL.appendingPathComponent(thumbnailFilename)
        let fm = FileManager.default

        if !fm.fileExists(atPath: origFileURL.path) {
            try fm.createDirectory(at: originalsURL, withIntermediateDirectories: true)
            try originalData.write(to: origFileURL, options: .atomic)
        }

        let thumbImage: UIImage
        if !fm.fileExists(atPath: thumbFileURL.path) {
            thumbImage = Self.downscaled(normalizedOriginal, maxLongestSide: Self.maxThumbnailDimension)
            if let thumbData = thumbImage.jpegData(compressionQuality: Self.thumbnailJPEGQuality) {
                try fm.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
                try thumbData.write(to: thumbFileURL, options: .atomic)
            }
        } else if let existingThumb = UIImage(contentsOfFile: thumbFileURL.path) {
            thumbImage = existingThumb
        } else {
            thumbImage = Self.downscaled(normalizedOriginal, maxLongestSide: Self.maxThumbnailDimension)
        }

        thumbnailCache.setObject(thumbImage, forKey: thumbnailFilename as NSString)
        originalCache.setObject(normalizedOriginal, forKey: localFilename as NSString)

        let width = Int32(max(1, normalizedOriginal.size.width.rounded()))
        let height = Int32(max(1, normalizedOriginal.size.height.rounded()))

        return StoredAsset(
            sha256: sha,
            localFilename: localFilename,
            thumbnailFilename: thumbnailFilename,
            byteSize: Int64(originalData.count),
            width: width,
            height: height,
            mimeType: "image/jpeg"
        )
    }

    /// Saves downloaded cloud image bytes to disk. For originals, automatically builds a local thumbnail.
    func saveDownloadedData(
        _ data: Data,
        preferredKey: String?,
        isThumbnail: Bool
    ) throws -> (filename: String, sha256: String, size: Int64, width: Int32, height: Int32) {
        guard let decoded = UIImage(data: data) else {
            throw StoreError.invalidImageData
        }

        let hash = (preferredKey?.isEmpty == false ? preferredKey! : Self.sha256Hex(data))
        let filename = hash.hasSuffix(".jpg") ? hash : "\(hash).jpg"
        let fm = FileManager.default

        if isThumbnail {
            try fm.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
            let url = thumbnailsURL.appendingPathComponent(filename)
            let normalized = Self.downscaled(decoded, maxLongestSide: Self.maxThumbnailDimension)
            let bytes = normalized.jpegData(compressionQuality: Self.thumbnailJPEGQuality) ?? data
            try bytes.write(to: url, options: .atomic)
            thumbnailCache.setObject(normalized, forKey: filename as NSString)
            return (filename, hash.replacingOccurrences(of: ".jpg", with: ""), Int64(bytes.count), Int32(normalized.size.width.rounded()), Int32(normalized.size.height.rounded()))
        } else {
            try fm.createDirectory(at: originalsURL, withIntermediateDirectories: true)
            let url = originalsURL.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            let realSha = Self.sha256Hex(data)
            originalCache.setObject(decoded, forKey: filename as NSString)

            try fm.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
            let thumbURL = thumbnailsURL.appendingPathComponent(filename)
            let thumb = Self.downscaled(decoded, maxLongestSide: Self.maxThumbnailDimension)
            if !fm.fileExists(atPath: thumbURL.path),
               let thumbBytes = thumb.jpegData(compressionQuality: Self.thumbnailJPEGQuality) {
                try thumbBytes.write(to: thumbURL, options: .atomic)
            }
            thumbnailCache.setObject(thumb, forKey: filename as NSString)

            return (filename, realSha, Int64(data.count), Int32(decoded.size.width.rounded()), Int32(decoded.size.height.rounded()))
        }
    }

    // MARK: - Loading

    func thumbnailURL(for filename: String) -> URL {
        thumbnailsURL.appendingPathComponent(filename)
    }

    func originalURL(for filename: String) -> URL {
        originalsURL.appendingPathComponent(filename)
    }

    func loadThumbnail(filename: String?) -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        if let cached = thumbnailCache.object(forKey: filename as NSString) {
            return cached
        }
        let path = thumbnailsURL.appendingPathComponent(filename).path
        guard let image = UIImage(contentsOfFile: path) else { return nil }
        thumbnailCache.setObject(image, forKey: filename as NSString)
        return image
    }

    func loadOriginal(filename: String?) -> UIImage? {
        guard let filename, !filename.isEmpty else { return nil }
        if let cached = originalCache.object(forKey: filename as NSString) {
            return cached
        }
        let path = originalsURL.appendingPathComponent(filename).path
        guard let image = UIImage(contentsOfFile: path) else { return nil }
        originalCache.setObject(image, forKey: filename as NSString)
        return image
    }

    func loadThumbnail(for attachment: TransactionAttachment) -> UIImage? {
        if let thumb = loadThumbnail(filename: attachment.thumbnailFilename) {
            return thumb
        }
        return loadOriginal(filename: attachment.localFilename)
    }

    func loadOriginal(for attachment: TransactionAttachment) -> UIImage? {
        loadOriginal(filename: attachment.localFilename)
    }

    func originalData(filename: String?) -> Data? {
        guard let filename, !filename.isEmpty else { return nil }
        let url = originalsURL.appendingPathComponent(filename)
        return try? Data(contentsOf: url)
    }

    func hasOriginalFile(filename: String?) -> Bool {
        guard let filename, !filename.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: originalsURL.appendingPathComponent(filename).path)
    }

    func hasThumbnailFile(filename: String?) -> Bool {
        guard let filename, !filename.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: thumbnailsURL.appendingPathComponent(filename).path)
    }

    // MARK: - Maintenance & GC

    /// Deletes on-disk original and thumbnail files that are no longer referenced by any TransactionAttachment.
    @discardableResult
    func cleanupUnusedFiles(in context: NSManagedObjectContext) -> Int {
        var referencedOriginals = Set<String>()
        var referencedThumbs = Set<String>()

        context.performAndWait {
            let request = NSFetchRequest<TransactionAttachment>(entityName: "TransactionAttachment")
            let rows = (try? context.fetch(request)) ?? []
            for row in rows where !row.isDeleted {
                if let orig = row.localFilename, !orig.isEmpty {
                    referencedOriginals.insert(orig)
                }
                if let thumb = row.thumbnailFilename, !thumb.isEmpty {
                    referencedThumbs.insert(thumb)
                }
            }
        }

        let fm = FileManager.default
        var removed = 0

        for (dir, keep) in [(originalsURL, referencedOriginals), (thumbnailsURL, referencedThumbs)] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files {
                let name = file.lastPathComponent
                if !keep.contains(name) {
                    if (try? fm.removeItem(at: file)) != nil {
                        removed += 1
                    }
                    originalCache.removeObject(forKey: name as NSString)
                    thumbnailCache.removeObject(forKey: name as NSString)
                }
            }
        }

        return removed
    }

    /// Removes local original images ONLY for attachments already synced to the cloud, preserving thumbnails.
    /// Returns bytes freed.
    @discardableResult
    func clearSyncedOriginalCache(in context: NSManagedObjectContext) -> Int64 {
        var syncedOnly = Set<String>()
        var unsynced = Set<String>()

        context.performAndWait {
            let request = NSFetchRequest<TransactionAttachment>(entityName: "TransactionAttachment")
            let rows = (try? context.fetch(request)) ?? []
            for row in rows where !row.isDeleted {
                guard let orig = row.localFilename, !orig.isEmpty else { continue }
                if let cloudId = row.cloudFileId, !cloudId.isEmpty, row.state == .synced {
                    syncedOnly.insert(orig)
                } else {
                    unsynced.insert(orig)
                }
            }
            let removable = syncedOnly.subtracting(unsynced)
            for row in rows where !row.isDeleted {
                if let orig = row.localFilename, removable.contains(orig) {
                    row.localFilename = nil
                    row.state = .cloudOnly
                }
            }
            if context.hasChanges {
                try? context.save()
            }
        }

        let candidates = syncedOnly.subtracting(unsynced)
        let fm = FileManager.default
        var freed: Int64 = 0

        for name in candidates {
            let url = originalsURL.appendingPathComponent(name)
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                freed += Int64(size)
            }
            try? fm.removeItem(at: url)
            originalCache.removeObject(forKey: name as NSString)
        }

        return freed
    }

    func diskUsageBytes() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for dir in [originalsURL, thumbnailsURL] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for file in files {
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        return total
    }

    func scheduleCleanup(in container: NSPersistentContainer) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let bg = container.newBackgroundContext()
            _ = self.cleanupUnusedFiles(in: bg)
        }
    }

    // MARK: - Helpers

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func downscaled(_ image: UIImage, maxLongestSide: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }

        let longest = max(size.width, size.height)
        let scale = min(1, maxLongestSide / longest)
        let targetSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
