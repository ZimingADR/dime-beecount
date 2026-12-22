//
//  SyncOutboxStore.swift
//  dime
//
//  Atomic disk-persisted queue of pending local entity changes and delete tombstones.
//  Enforces push dependency ordering: account -> category -> budget -> transaction.
//

import Foundation

struct OutboxItem: Codable, Equatable, Identifiable {
    enum EntityKind: String, Codable {
        case account
        case category
        case budget
        case mainBudget
        case transaction

        var wireEntityType: String {
            switch self {
            case .account: return "account"
            case .category: return "category"
            case .budget, .mainBudget: return "budget"
            case .transaction: return "transaction"
            }
        }

        var scope: String {
            switch self {
            case .account, .category: return "user"
            case .budget, .mainBudget, .transaction: return "ledger"
            }
        }

        var priority: Int {
            switch self {
            case .account: return 0
            case .category: return 1
            case .budget, .mainBudget: return 2
            case .transaction: return 3
            }
        }
    }

    enum Action: String, Codable {
        case upsert
        case delete
    }

    var id: String { "\(kind.wireEntityType):\(syncId)" }

    let kind: EntityKind
    let syncId: String
    var action: Action
    var updatedAt: Date
    var operationId: String
    var isTransfer: Bool
    var retryCount: Int
    var lastError: String?
}

final class SyncOutboxStore {
    let fileURL: URL
    private let lock = NSLock()
    private var itemsByKey: [String: OutboxItem] = [:]

    init(fileURL: URL = AttachmentStoragePaths.syncDirectory().appendingPathComponent("outbox.json")) {
        self.fileURL = fileURL
        loadLocked()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return itemsByKey.count
    }

    func allOrdered() -> [OutboxItem] {
        lock.lock()
        defer { lock.unlock() }
        return itemsByKey.values.sorted {
            if $0.kind.priority != $1.kind.priority {
                return $0.kind.priority < $1.kind.priority
            }
            return $0.updatedAt < $1.updatedAt
        }
    }

    func enqueue(
        kind: OutboxItem.EntityKind,
        syncId: String,
        action: OutboxItem.Action,
        updatedAt: Date = Date.now,
        isTransfer: Bool = false
    ) {
        guard !syncId.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        let key = "\(kind.wireEntityType):\(syncId)"
        let item = OutboxItem(
            kind: kind,
            syncId: syncId,
            action: action,
            updatedAt: updatedAt,
            operationId: UUID().uuidString.lowercased(),
            isTransfer: isTransfer,
            retryCount: 0,
            lastError: nil
        )
        itemsByKey[key] = item
        saveLocked()
    }

    func enqueue(batch: DataController.LocalSyncBatch) {
        guard !batch.items.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        for entry in batch.items {
            guard let kind = OutboxItem.EntityKind(rawValue: entry.kind.rawValue), !entry.syncId.isEmpty else { continue }
            let action: OutboxItem.Action = entry.action == .delete ? .delete : .upsert
            let key = "\(kind.wireEntityType):\(entry.syncId)"
            itemsByKey[key] = OutboxItem(
                kind: kind,
                syncId: entry.syncId,
                action: action,
                updatedAt: entry.updatedAt,
                operationId: UUID().uuidString.lowercased(),
                isTransfer: entry.isTransfer,
                retryCount: 0,
                lastError: nil
            )
        }
        saveLocked()
    }

    func remove(ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for id in ids {
            itemsByKey.removeValue(forKey: id)
        }
        saveLocked()
    }

    func markFailure(id: String, reason: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var item = itemsByKey[id] else { return }
        item.retryCount += 1
        item.lastError = reason
        itemsByKey[id] = item
        saveLocked()
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        itemsByKey.removeAll()
        saveLocked()
    }

    private func loadLocked() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([OutboxItem].self, from: data) else {
            itemsByKey = [:]
            return
        }
        itemsByKey = Dictionary(decoded.map { ($0.id, $0) }, uniquingKeysWith: { first, last in
            first.updatedAt >= last.updatedAt ? first : last
        })
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(Array(itemsByKey.values)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
