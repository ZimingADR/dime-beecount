//
//  BeeCountMapperTests.swift
//  dimeTests
//

import CoreData
@testable import dime
import XCTest

final class BeeCountMapperTests: XCTestCase {
    private var container: NSPersistentContainer!
    private var mapper: EntityMapper!

    override func setUpWithError() throws {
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

        mapper = EntityMapper(
            ledgerId: "ledger-1",
            mainCurrency: "CNY",
            mainAccountSyncId: "acc-main",
            mainAccountName: "Main"
        )
    }

    func testTimestampParsingFormats() {
        XCTAssertNotNil(BeeCountDateCodec.parse("2026-12-22T07:12:52+00:00"))
        XCTAssertNotNil(BeeCountDateCodec.parse("2026-12-22T07:12:52Z"))
        XCTAssertNotNil(BeeCountDateCodec.parse("2026-12-22T07:12:52.123Z"))
        XCTAssertNotNil(BeeCountDateCodec.parse("2026-12-22 07:13:23.003759"))
        XCTAssertNotNil(BeeCountDateCodec.parse("2026-12-22 07:13:23"))
    }

    func testAccountCategoryAndBudgetRoundTrip() throws {
        let ctx = container.viewContext

        let accChange = SyncChangeOut(
            change_id: 1,
            ledger_id: nil,
            entity_type: "account",
            entity_sync_id: "acc-bank-1",
            action: "upsert",
            payload: [
                "syncId": .string("acc-bank-1"),
                "name": .string("CMB Card"),
                "type": .string("bank"),
                "currency": .string("CNY"),
                "initialBalance": .double(5000),
                "hidden": .bool(false)
            ],
            updated_at: "2026-12-22 07:00:00.000000",
            updated_by_device_id: "web",
            scope: "user"
        )
        XCTAssertTrue(mapper.applyRemoteChange(accChange, in: ctx))

        let catChange = SyncChangeOut(
            change_id: 2,
            ledger_id: nil,
            entity_type: "category",
            entity_sync_id: "cat-food-1",
            action: "upsert",
            payload: [
                "syncId": .string("cat-food-1"),
                "name": .string("Dining"),
                "kind": .string("expense"),
                "level": .int(1),
                "sortOrder": .int(2),
                "icon": .string("restaurant"),
                "iconType": .string("material")
            ],
            updated_at: "2026-12-22T07:01:00Z",
            updated_by_device_id: "web",
            scope: "user"
        )
        XCTAssertTrue(mapper.applyRemoteChange(catChange, in: ctx))

        let totalBudgetChange = SyncChangeOut(
            change_id: 3,
            ledger_id: "ledger-1",
            entity_type: "budget",
            entity_sync_id: "bgt-total",
            action: "upsert",
            payload: [
                "syncId": .string("bgt-total"),
                "type": .string("total"),
                "amount": .double(3000),
                "period": .string("monthly"),
                "startDay": .int(1),
                "enabled": .bool(true),
                "ledgerSyncId": .string("ledger-1")
            ],
            updated_at: "2026-12-22T07:02:00Z",
            updated_by_device_id: "web",
            scope: "ledger"
        )
        XCTAssertTrue(mapper.applyRemoteChange(totalBudgetChange, in: ctx))

        let catBudgetChange = SyncChangeOut(
            change_id: 4,
            ledger_id: "ledger-1",
            entity_type: "budget",
            entity_sync_id: "bgt-food",
            action: "upsert",
            payload: [
                "syncId": .string("bgt-food"),
                "type": .string("category"),
                "categoryId": .string("cat-food-1"),
                "amount": .double(800),
                "period": .string("monthly"),
                "startDay": .int(1),
                "enabled": .bool(true),
                "ledgerSyncId": .string("ledger-1")
            ],
            updated_at: "2026-12-22T07:02:00Z",
            updated_by_device_id: "web",
            scope: "ledger"
        )
        XCTAssertTrue(mapper.applyRemoteChange(catBudgetChange, in: ctx))
        try ctx.save()

        let cats = try ctx.fetch(Category.fetchRequest())
        XCTAssertEqual(cats.count, 1)
        XCTAssertEqual(cats.first?.emoji, "🍽️")
        XCTAssertEqual(cats.first?.remoteIcon, "restaurant")

        // Round-trip category preserves original Material icon.
        let outCatItem = OutboxItem(kind: .category, syncId: "cat-food-1", action: .upsert, updatedAt: Date(), operationId: "op1", isTransfer: false, retryCount: 0, lastError: nil)
        let outCatChange = try XCTUnwrap(mapper.makeChange(for: outCatItem, in: ctx))
        XCTAssertEqual(outCatChange.payload["icon"]?.stringValue, "restaurant")
        XCTAssertEqual(outCatChange.payload["iconType"]?.stringValue, "material")

        let mainBudgets = try ctx.fetch(MainBudget.fetchRequest())
        XCTAssertEqual(mainBudgets.count, 1)
        XCTAssertEqual(mainBudgets.first?.amount, 3000)

        let budgets = try ctx.fetch(Budget.fetchRequest())
        XCTAssertEqual(budgets.count, 1)
        XCTAssertEqual(budgets.first?.amount, 800)
        XCTAssertEqual(budgets.first?.category?.syncId, "cat-food-1")
    }

    func testTransferTwoLegCoalescingAndAttachmentOrder() throws {
        let ctx = container.viewContext
        let savings = Account(context: ctx)
        savings.id = UUID()
        savings.syncId = "acc-savings"
        savings.name = "Savings"

        let transferUUID = UUID()
        let outLeg = Transaction(context: ctx)
        outLeg.id = UUID()
        outLeg.transferID = transferUUID
        outLeg.income = false
        outLeg.amount = 250
        outLeg.currencyCode = "CNY"
        outLeg.date = Date(timeIntervalSince1970: 1_766_390_000)
        outLeg.note = "Move to savings"
        outLeg.account = nil // Main

        let inLeg = Transaction(context: ctx)
        inLeg.id = UUID()
        inLeg.transferID = transferUUID
        inLeg.income = true
        inLeg.amount = 250
        inLeg.currencyCode = "CNY"
        inLeg.date = outLeg.date
        inLeg.note = "Move to savings"
        inLeg.account = savings

        let att2 = TransactionAttachment(context: ctx)
        att2.id = UUID()
        att2.cloudFileId = "file-b"
        att2.sha256 = "bbbbbbbb"
        att2.sortOrder = 1
        att2.byteSize = 200
        att2.transaction = outLeg

        let att1 = TransactionAttachment(context: ctx)
        att1.id = UUID()
        att1.cloudFileId = "file-a"
        att1.sha256 = "aaaaaaaa"
        att1.sortOrder = 0
        att1.byteSize = 100
        att1.transaction = outLeg

        outLeg.refreshAttachmentCount()
        try ctx.save()

        let payload = try XCTUnwrap(mapper.makeTransactionPayload(syncId: transferUUID.uuidString, isTransferHint: true, in: ctx))
        XCTAssertEqual(payload.type, "transfer")
        XCTAssertEqual(payload.fromAccountId, "acc-main")
        XCTAssertEqual(payload.toAccountId, "acc-savings")
        XCTAssertEqual(payload.attachments?.map(\.cloudFileId), ["file-a", "file-b"])

        // Clearing attachments via empty array [] removes them on pull.
        let clearChange = SyncChangeOut(
            change_id: 99,
            ledger_id: "ledger-1",
            entity_type: "transaction",
            entity_sync_id: transferUUID.uuidString,
            action: "upsert",
            payload: [
                "syncId": .string(transferUUID.uuidString),
                "type": .string("transfer"),
                "amount": .double(250),
                "happenedAt": .string("2026-12-22T07:53:20Z"),
                "note": .string("Move to savings"),
                "fromAccountId": .string("acc-main"),
                "toAccountId": .string("acc-savings"),
                "attachments": .array([])
            ],
            updated_at: "2026-12-22T09:00:00Z",
            updated_by_device_id: "web",
            scope: "ledger"
        )
        XCTAssertTrue(mapper.applyRemoteChange(clearChange, in: ctx))
        try ctx.save()

        let updatedLegs = mapper.fetchTransactions(matchingSyncOrTransferId: transferUUID.uuidString, in: ctx)
        XCTAssertEqual(updatedLegs.count, 2)
        XCTAssertEqual(updatedLegs.flatMap(\.orderedAttachments).count, 0)
    }

    func testLWWKeepsNewerLocalRecord() throws {
        let ctx = container.viewContext
        let tx = Transaction(context: ctx)
        tx.id = UUID()
        tx.syncId = "tx-lww"
        tx.amount = 99
        tx.note = "Local newer"
        tx.updatedAt = BeeCountDateCodec.parse("2026-12-22T10:00:00Z")
        try ctx.save()

        let olderRemote = SyncChangeOut(
            change_id: 10,
            ledger_id: "ledger-1",
            entity_type: "transaction",
            entity_sync_id: "tx-lww",
            action: "upsert",
            payload: [
                "syncId": .string("tx-lww"),
                "type": .string("expense"),
                "amount": .double(11),
                "happenedAt": .string("2026-12-22T08:00:00Z"),
                "note": .string("Remote older")
            ],
            updated_at: "2026-12-22T09:00:00Z",
            updated_by_device_id: "web",
            scope: "ledger"
        )
        XCTAssertFalse(mapper.applyRemoteChange(olderRemote, in: ctx))
        XCTAssertEqual(tx.amount, 99)
        XCTAssertEqual(tx.note, "Local newer")
    }
}
