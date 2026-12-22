//
//  TransactionAttachment+Helpers.swift
//  dime
//
//  Convenience accessors for TransactionAttachment and sync identifiers.
//

import CoreData
import Foundation

enum AttachmentUploadState: Int16 {
    case pendingUpload = 0
    case uploading = 1
    case synced = 2
    case failed = 3
    case cloudOnly = 4
}

extension TransactionAttachment {
    var state: AttachmentUploadState {
        get { AttachmentUploadState(rawValue: uploadState) ?? .pendingUpload }
        set { uploadState = newValue.rawValue }
    }

    var resolvedId: UUID {
        if let id { return id }
        let generated = UUID()
        id = generated
        return generated
    }

    var displayFileName: String {
        if let originalName, !originalName.isEmpty {
            return originalName
        }
        if let sha256, sha256.count >= 8 {
            return "att_\(sha256.prefix(8)).jpg"
        }
        return "att_\(resolvedId.uuidString.prefix(8).lowercased()).jpg"
    }
}

extension Transaction {
    var orderedAttachments: [TransactionAttachment] {
        guard let set = attachments as? Set<TransactionAttachment> else {
            return []
        }
        return set
            .filter { !$0.isDeleted }
            .sorted {
                if $0.sortOrder != $1.sortOrder {
                    return $0.sortOrder < $1.sortOrder
                }
                return ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
            }
    }

    func refreshAttachmentCount() {
        let count = Int16(min(Int(Int16.max), orderedAttachments.count))
        if attachmentCount != count {
            attachmentCount = count
        }
    }

    var resolvedSyncId: String {
        if let transferID {
            return transferID.uuidString
        }
        if let syncId, !syncId.isEmpty {
            return syncId
        }
        let generated = (id ?? UUID()).uuidString
        syncId = generated
        return generated
    }

    /// The leg that owns attachments for a transfer (outgoing leg when present).
    var attachmentOwnerLeg: Transaction {
        if isTransfer, income, let counterpart = transferCounterpart, !counterpart.isGone {
            return counterpart
        }
        return self
    }
}

extension Category {
    var resolvedSyncId: String {
        if let syncId, !syncId.isEmpty {
            return syncId
        }
        let generated = (id ?? UUID()).uuidString
        syncId = generated
        return generated
    }
}

extension Account {
    var resolvedSyncId: String {
        if let syncId, !syncId.isEmpty {
            return syncId
        }
        let generated = (id ?? UUID()).uuidString
        syncId = generated
        return generated
    }
}

extension Budget {
    var resolvedSyncId: String {
        if let syncId, !syncId.isEmpty {
            return syncId
        }
        let generated = (id ?? UUID()).uuidString
        syncId = generated
        return generated
    }
}

extension MainBudget {
    var resolvedSyncId: String {
        if let syncId, !syncId.isEmpty {
            return syncId
        }
        let generated = UUID().uuidString
        syncId = generated
        return generated
    }
}
