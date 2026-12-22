//
//  AttachmentStoreTests.swift
//  dimeTests
//

import CoreData
@testable import dime
import UIKit
import XCTest

final class AttachmentStoreTests: XCTestCase {
    private var tempRoot: URL!
    private var store: AttachmentStore!
    private var container: NSPersistentContainer!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("dime-att-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        store = AttachmentStore(rootURL: tempRoot)

        let modelURL = try XCTUnwrap(Bundle(for: DataController.self).url(forResource: "MainModel", withExtension: "momd"))
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
        container = NSPersistentContainer(name: "MainModel", managedObjectModel: model)
        let desc = NSPersistentStoreDescription()
        desc.url = URL(fileURLWithPath: "/dev/null")
        container.persistentStoreDescriptions = [desc]
        let exp = expectation(description: "load store")
        container.loadPersistentStores { _, error in
            XCTAssertNil(error)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeSolidImage(size: CGSize, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testDownscaleAndThumbnailDimensions() throws {
        let large = makeSolidImage(size: CGSize(width: 4000, height: 3000), color: .systemBlue)
        let asset = try store.storeImageSync(large)

        XCTAssertLessThanOrEqual(max(asset.width, asset.height), 2048)
        XCTAssertEqual(asset.width, 2048)
        XCTAssertEqual(asset.height, 1536)
        XCTAssertTrue(store.hasOriginalFile(filename: asset.localFilename))
        XCTAssertTrue(store.hasThumbnailFile(filename: asset.thumbnailFilename))

        let thumb = try XCTUnwrap(store.loadThumbnail(filename: asset.thumbnailFilename))
        XCTAssertLessThanOrEqual(max(thumb.size.width, thumb.size.height), 320)
    }

    func testSHA256DeduplicationAndRefCountedCleanup() throws {
        let image = makeSolidImage(size: CGSize(width: 400, height: 300), color: .systemGreen)
        let first = try store.storeImageSync(image)
        let second = try store.storeImageSync(image)

        XCTAssertEqual(first.sha256, second.sha256)
        XCTAssertEqual(first.localFilename, second.localFilename)

        let ctx = container.viewContext
        let tx1 = Transaction(context: ctx)
        tx1.id = UUID()
        tx1.amount = 10
        let att1 = TransactionAttachment(context: ctx)
        att1.id = UUID()
        att1.sha256 = first.sha256
        att1.localFilename = first.localFilename
        att1.thumbnailFilename = first.thumbnailFilename
        att1.transaction = tx1

        let tx2 = Transaction(context: ctx)
        tx2.id = UUID()
        tx2.amount = 20
        let att2 = TransactionAttachment(context: ctx)
        att2.id = UUID()
        att2.sha256 = second.sha256
        att2.localFilename = second.localFilename
        att2.thumbnailFilename = second.thumbnailFilename
        att2.transaction = tx2
        try ctx.save()

        // Delete only first attachment: file MUST stay because tx2 still references it.
        ctx.delete(att1)
        try ctx.save()
        XCTAssertEqual(store.cleanupUnusedFiles(in: ctx), 0)
        XCTAssertTrue(store.hasOriginalFile(filename: first.localFilename))

        // Delete second attachment: both original & thumbnail should be removed.
        ctx.delete(att2)
        try ctx.save()
        XCTAssertEqual(store.cleanupUnusedFiles(in: ctx), 2)
        XCTAssertFalse(store.hasOriginalFile(filename: first.localFilename))
        XCTAssertFalse(store.hasThumbnailFile(filename: first.thumbnailFilename))
    }

    func testClearSyncedOriginalCachePreservesUnsyncedAndThumbnails() throws {
        let img1 = makeSolidImage(size: CGSize(width: 500, height: 400), color: .red)
        let img2 = makeSolidImage(size: CGSize(width: 500, height: 400), color: .orange)
        let syncedAsset = try store.storeImageSync(img1)
        let pendingAsset = try store.storeImageSync(img2)

        let ctx = container.viewContext
        let syncedAtt = TransactionAttachment(context: ctx)
        syncedAtt.id = UUID()
        syncedAtt.cloudFileId = "cloud-123"
        syncedAtt.sha256 = syncedAsset.sha256
        syncedAtt.localFilename = syncedAsset.localFilename
        syncedAtt.thumbnailFilename = syncedAsset.thumbnailFilename
        syncedAtt.uploadState = AttachmentUploadState.synced.rawValue

        let pendingAtt = TransactionAttachment(context: ctx)
        pendingAtt.id = UUID()
        pendingAtt.sha256 = pendingAsset.sha256
        pendingAtt.localFilename = pendingAsset.localFilename
        pendingAtt.thumbnailFilename = pendingAsset.thumbnailFilename
        pendingAtt.uploadState = AttachmentUploadState.pendingUpload.rawValue
        try ctx.save()

        let freed = store.clearSyncedOriginalCache(in: ctx)
        XCTAssertGreaterThan(freed, 0)
        XCTAssertFalse(store.hasOriginalFile(filename: syncedAsset.localFilename))
        XCTAssertTrue(store.hasThumbnailFile(filename: syncedAsset.thumbnailFilename))
        XCTAssertEqual(syncedAtt.state, .cloudOnly)

        XCTAssertTrue(store.hasOriginalFile(filename: pendingAsset.localFilename))
        XCTAssertEqual(pendingAtt.state, .pendingUpload)
    }
}
