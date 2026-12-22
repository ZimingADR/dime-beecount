//
//  EntityMapper.swift
//  dime
//
//  Clean-room bidirectional mapper between Dime Core Data entities and
//  BeeCount-Cloud v1.12.0 SyncChange payloads (accounts, categories, budgets,
//  transactions, transfers, and ordered image attachments).
//

import CoreData
import Foundation

enum BeeCountIconMapper {
    static let materialToEmoji: [String: String] = [
        "restaurant": "🍽️", "restaurant_menu": "🍽️", "local_dining": "🍴", "fastfood": "🍔",
        "lunch_dining": "🍱", "dinner_dining": "🍲", "breakfast_dining": "🥐", "free_breakfast": "☕️",
        "coffee": "☕️", "local_cafe": "☕️", "local_bar": "🍻", "wine_bar": "🍷",
        "liquor": "🍾", "cake": "🍰", "icecream": "🍦", "bakery_dining": "🥖",
        "local_pizza": "🍕", "ramen_dining": "🍜", "delivery_dining": "🛵",
        "shopping_cart": "🛒", "shopping_bag": "🛍️", "shopping_basket": "🧺", "local_grocery_store": "🥦",
        "local_mall": "🏬", "store": "🏪", "storefront": "🏪", "checkroom": "👕",
        "directions_car": "🚗", "local_taxi": "🚕", "directions_bus": "🚌", "directions_subway": "🚇",
        "train": "🚆", "directions_railway": "🚆", "flight": "✈️", "local_gas_station": "⛽️",
        "local_parking": "🅿️", "directions_bike": "🚲", "pedal_bike": "🚲", "toll": "🛣️",
        "home": "🏠", "house": "🏠", "apartment": "🏢", "chair": "🪑", "weekend": "🛋️",
        "local_laundry_service": "🧺", "cleaning_services": "🧹", "water_drop": "💧",
        "electric_bolt": "⚡️", "flash_on": "⚡️", "wifi": "📶", "phone_iphone": "📱",
        "local_hospital": "🏥", "medical_services": "🩺", "medication": "💊", "local_pharmacy": "💊",
        "healing": "🩹", "accessible": "♿️", "fitness_center": "🏋️", "sports": "⚽️",
        "sports_soccer": "⚽️", "sports_basketball": "🏀", "spa": "🧘",
        "movie": "🎬", "music_note": "🎵", "games": "🎮", "sports_esports": "🎮",
        "local_activity": "🎟️", "theater_comedy": "🎭", "celebration": "🎉", "nightlife": "🌃",
        "school": "🎓", "book": "📚", "menu_book": "📖", "auto_stories": "📖", "library_books": "📚",
        "work": "💼", "work_outline": "💼", "business_center": "💼", "computer": "💻", "laptop": "💻",
        "pets": "🐾", "pet_supplies": "🐾", "child_care": "👶", "family_restroom": "👨‍👩‍👧",
        "card_giftcard": "🎁", "redeem": "🎁", "favorite": "❤️", "volunteer_activism": "🤝",
        "payments": "💰", "paid": "💵", "attach_money": "💵", "currency_yen": "¥",
        "account_balance": "🏦", "account_balance_wallet": "👛", "wallet": "👛",
        "credit_card": "💳", "savings": "🐷", "trending_up": "📈", "trending_down": "📉",
        "swap_horiz": "🔄", "currency_exchange": "💱", "receipt": "🧾", "receipt_long": "🧾",
        "subscriptions": "🔁", "autorenew": "🔁", "security": "🛡️", "build": "🔧",
        "content_cut": "✂️", "face_retouching_natural": "💄", "eco": "🌿", "park": "🌳",
        "flight_takeoff": "🛫", "hotel": "🏨", "beach_access": "🏖️", "hiking": "🥾",
        "category": "📦", "sell": "🏷️", "label": "🏷️", "local_offer": "🏷️", "star": "⭐️"
    ]

    static func emoji(for icon: String?, iconType: String?, income: Bool) -> String {
        guard let icon, !icon.isEmpty else {
            return income ? "💰" : "💸"
        }
        if iconType == "emoji" {
            return icon
        }
        if let mapped = materialToEmoji[icon] {
            return mapped
        }
        // If the string already contains a non-ASCII symbol (likely an emoji), keep it.
        if icon.unicodeScalars.contains(where: { $0.value > 0x00FF }) {
            return icon
        }
        return income ? "💰" : "💸"
    }

    static func materialIcon(for emoji: String) -> String? {
        materialToEmoji.first(where: { $0.value == emoji })?.key
    }

    static let palette = [
        "#FF6B6B", "#FF9F43", "#FECA57", "#1DD1A1", "#48DBFB",
        "#54A0FF", "#5F27CD", "#FF9FF3", "#10AC84", "#EE5253"
    ]

    static func color(for seed: String) -> String {
        let hash = seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

struct EntityMapper {
    let ledgerId: String
    let mainCurrency: String
    let mainAccountSyncId: String?
    let mainAccountName: String

    init(
        ledgerId: String,
        mainCurrency: String,
        mainAccountSyncId: String? = nil,
        mainAccountName: String = "Main"
    ) {
        self.ledgerId = ledgerId
        self.mainCurrency = mainCurrency.uppercased()
        self.mainAccountSyncId = mainAccountSyncId
        self.mainAccountName = mainAccountName
    }

    // MARK: - Outbound (Core Data -> SyncChangeIn)

    func makeChange(for item: OutboxItem, in context: NSManagedObjectContext) -> SyncChangeIn? {
        if item.action == .delete {
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: item.kind.scope == "ledger" ? ledgerId : nil,
                entity_type: item.kind.wireEntityType,
                entity_sync_id: item.syncId,
                action: "delete",
                payload: [:],
                updated_at: BeeCountDateCodec.format(item.updatedAt),
                scope: item.kind.scope
            )
        }

        switch item.kind {
        case .account:
            guard let account = fetchAccount(syncId: item.syncId, in: context) else { return nil }
            let payload = BeeCountAccountPayload(
                syncId: account.resolvedSyncId,
                name: account.name ?? "Account",
                type: account.remoteType ?? "cash",
                currency: mainCurrency,
                initialBalance: account.startingBalance,
                note: "",
                hidden: account.closedAt != nil
            )
            guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: nil,
                entity_type: "account",
                entity_sync_id: payload.syncId,
                action: "upsert",
                payload: obj,
                updated_at: BeeCountDateCodec.format(account.updatedAt ?? item.updatedAt),
                scope: "user"
            )

        case .category:
            guard let category = fetchCategory(syncId: item.syncId, in: context) else { return nil }
            let emoji = category.wrappedEmoji
            let iconValue: String
            let iconTypeValue: String
            if let remoteIcon = category.remoteIcon, !remoteIcon.isEmpty,
               let remoteType = category.remoteIconType, !remoteType.isEmpty {
                iconValue = remoteIcon
                iconTypeValue = remoteType
            } else if let mat = BeeCountIconMapper.materialIcon(for: emoji) {
                iconValue = mat
                iconTypeValue = "material"
            } else {
                iconValue = emoji
                iconTypeValue = "emoji"
            }
            let payload = BeeCountCategoryPayload(
                syncId: category.resolvedSyncId,
                name: category.wrappedName,
                kind: category.income ? "income" : "expense",
                level: 1,
                sortOrder: Int(category.order),
                icon: iconValue,
                iconType: iconTypeValue,
                parentName: nil,
                parentSyncId: nil
            )
            guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: nil,
                entity_type: "category",
                entity_sync_id: payload.syncId,
                action: "upsert",
                payload: obj,
                updated_at: BeeCountDateCodec.format(category.updatedAt ?? item.updatedAt),
                scope: "user"
            )

        case .budget:
            guard let budget = fetchBudget(syncId: item.syncId, in: context) else { return nil }
            let period = Self.budgetPeriod(from: budget.type)
            let startDay = Self.clampedStartDay(from: budget.startDate)
            let payload = BeeCountBudgetPayload(
                syncId: budget.resolvedSyncId,
                type: "category",
                categoryId: budget.category?.resolvedSyncId,
                amount: budget.amount,
                period: period,
                startDay: startDay,
                enabled: true,
                ledgerSyncId: ledgerId
            )
            guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: ledgerId,
                entity_type: "budget",
                entity_sync_id: payload.syncId,
                action: "upsert",
                payload: obj,
                updated_at: BeeCountDateCodec.format(budget.updatedAt ?? item.updatedAt),
                scope: "ledger"
            )

        case .mainBudget:
            guard let mainBudget = fetchMainBudget(syncId: item.syncId, in: context) else { return nil }
            let period = Self.budgetPeriod(from: mainBudget.type)
            let startDay = Self.clampedStartDay(from: mainBudget.startDate)
            let payload = BeeCountBudgetPayload(
                syncId: mainBudget.resolvedSyncId,
                type: "total",
                categoryId: nil,
                amount: mainBudget.amount,
                period: period,
                startDay: startDay,
                enabled: true,
                ledgerSyncId: ledgerId
            )
            guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: ledgerId,
                entity_type: "budget",
                entity_sync_id: payload.syncId,
                action: "upsert",
                payload: obj,
                updated_at: BeeCountDateCodec.format(mainBudget.updatedAt ?? item.updatedAt),
                scope: "ledger"
            )

        case .transaction:
            guard let payload = makeTransactionPayload(syncId: item.syncId, isTransferHint: item.isTransfer, in: context) else {
                return nil
            }
            guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
            let updatedAt = fetchTransactionUpdatedAt(syncId: item.syncId, in: context) ?? item.updatedAt
            return SyncChangeIn(
                operation_id: item.operationId,
                ledger_id: ledgerId,
                entity_type: "transaction",
                entity_sync_id: payload.syncId,
                action: "upsert",
                payload: obj,
                updated_at: BeeCountDateCodec.format(updatedAt),
                scope: "ledger"
            )
        }
    }

    func hasUnuploadedAttachments(forTransactionSyncId syncId: String, in context: NSManagedObjectContext) -> Bool {
        let legs = fetchTransactions(matchingSyncOrTransferId: syncId, in: context)
        for tx in legs {
            for att in tx.orderedAttachments {
                if (att.cloudFileId ?? "").isEmpty {
                    return true
                }
            }
        }
        return false
    }

    func makeMainAccountSyntheticChange(syncId: String, updatedAt: Date = Date.now) -> SyncChangeIn? {
        let payload = BeeCountAccountPayload(
            syncId: syncId,
            name: mainAccountName,
            type: "cash",
            currency: mainCurrency,
            initialBalance: 0,
            note: "Main",
            hidden: false
        )
        guard let obj = try? JSONValue.fromEncodable(payload) else { return nil }
        return SyncChangeIn(
            operation_id: UUID().uuidString.lowercased(),
            ledger_id: nil,
            entity_type: "account",
            entity_sync_id: syncId,
            action: "upsert",
            payload: obj,
            updated_at: BeeCountDateCodec.format(updatedAt),
            scope: "user"
        )
    }

    func makeTransactionPayload(
        syncId: String,
        isTransferHint: Bool = false,
        in context: NSManagedObjectContext
    ) -> BeeCountTransactionPayload? {
        let legs = fetchTransactions(matchingSyncOrTransferId: syncId, in: context)
        guard !legs.isEmpty else { return nil }

        let isTransfer = isTransferHint || legs.contains(where: { $0.transferID != nil })
        if isTransfer {
            let outgoing = legs.first(where: { !$0.income }) ?? legs[0]
            let incoming = legs.first(where: { $0.income && $0 !== outgoing })
            let fromAcc = outgoing.account
            let toAcc = incoming?.account
            let fromId = fromAcc?.resolvedSyncId ?? mainAccountSyncId
            let fromName = fromAcc?.name ?? (mainAccountSyncId != nil ? mainAccountName : nil)
            let toId = toAcc?.resolvedSyncId ?? (incoming != nil ? mainAccountSyncId : nil)
            let toName = toAcc?.name ?? ((incoming != nil && mainAccountSyncId != nil) ? mainAccountName : nil)

            var allAtts = outgoing.orderedAttachments
            if let incoming {
                let existingIds = Set(allAtts.map { $0.cloudFileId ?? $0.resolvedId.uuidString })
                for att in incoming.orderedAttachments where !existingIds.contains(att.cloudFileId ?? att.resolvedId.uuidString) {
                    allAtts.append(att)
                }
            }

            let code = (outgoing.currencyCode ?? mainCurrency).uppercased()
            let nativeAmount = (code != mainCurrency) ? CurrencyConverter.current().convert(outgoing.amount, from: code, on: outgoing.wrappedDate) : outgoing.amount

            return BeeCountTransactionPayload(
                syncId: syncId,
                type: "transfer",
                amount: outgoing.amount,
                happenedAt: BeeCountDateCodec.format(outgoing.wrappedDate),
                note: outgoing.wrappedNote,
                categoryId: nil,
                categoryName: nil,
                categoryKind: "transfer",
                accountId: nil,
                accountName: nil,
                fromAccountId: fromId,
                fromAccountName: fromName,
                toAccountId: toId,
                toAccountName: toName,
                attachments: Self.encodeAttachmentRefs(allAtts),
                excludeFromStats: false,
                excludeFromBudget: false,
                currencyCode: code,
                nativeAmount: nativeAmount ?? outgoing.amount,
                ledgerSyncId: ledgerId
            )
        } else {
            let tx = legs[0]
            let acc = tx.account
            let accId = acc?.resolvedSyncId ?? mainAccountSyncId
            let accName = acc?.name ?? (mainAccountSyncId != nil ? mainAccountName : nil)
            let code = (tx.currencyCode ?? mainCurrency).uppercased()
            let nativeAmount = (code != mainCurrency) ? CurrencyConverter.current().convert(tx.amount, from: code, on: tx.wrappedDate) : tx.amount

            return BeeCountTransactionPayload(
                syncId: tx.resolvedSyncId,
                type: tx.income ? "income" : "expense",
                amount: tx.amount,
                happenedAt: BeeCountDateCodec.format(tx.wrappedDate),
                note: tx.wrappedNote,
                categoryId: tx.category?.resolvedSyncId,
                categoryName: tx.category?.wrappedName,
                categoryKind: tx.income ? "income" : "expense",
                accountId: accId,
                accountName: accName,
                fromAccountId: nil,
                fromAccountName: nil,
                toAccountId: nil,
                toAccountName: nil,
                attachments: Self.encodeAttachmentRefs(tx.orderedAttachments),
                excludeFromStats: false,
                excludeFromBudget: false,
                currencyCode: code,
                nativeAmount: nativeAmount ?? tx.amount,
                ledgerSyncId: ledgerId
            )
        }
    }

    // MARK: - Inbound (SyncChangeOut -> Core Data)

    /// Applies one remote change inside `context` (caller is responsible for saving with `isApplyingRemoteSync = true`).
    @discardableResult
    func applyRemoteChange(_ change: SyncChangeOut, in context: NSManagedObjectContext) -> Bool {
        // Filter ledger-scoped entities to the bound ledger only.
        let scope = change.scope ?? ((change.entity_type == "account" || change.entity_type == "category" || change.entity_type == "tag") ? "user" : "ledger")
        if scope == "ledger", let remoteLedger = change.ledger_id, remoteLedger != ledgerId {
            return false
        }

        let remoteUpdatedAt = BeeCountDateCodec.parse(change.updated_at) ?? Date.now

        switch change.entity_type {
        case "account":
            return applyAccountChange(change, updatedAt: remoteUpdatedAt, in: context)
        case "category":
            return applyCategoryChange(change, updatedAt: remoteUpdatedAt, in: context)
        case "budget":
            return applyBudgetChange(change, updatedAt: remoteUpdatedAt, in: context)
        case "transaction":
            return applyTransactionChange(change, updatedAt: remoteUpdatedAt, in: context)
        default:
            return false
        }
    }

    private func applyAccountChange(_ change: SyncChangeOut, updatedAt: Date, in context: NSManagedObjectContext) -> Bool {
        // MainAccount is represented virtually in Dime (transaction.account == nil).
        if let mainSyncId = mainAccountSyncId, change.entity_sync_id == mainSyncId {
            return false
        }

        if change.action == "delete" {
            if let existing = fetchAccount(syncId: change.entity_sync_id, in: context) {
                if let localDate = existing.updatedAt, localDate > updatedAt { return false }
                context.delete(existing)
                return true
            }
            return false
        }

        guard let payload = try? JSONValue.object(change.payload).decodeObject(BeeCountAccountPayload.self) else {
            return false
        }

        let existing = fetchAccount(syncId: payload.syncId, in: context)
            ?? fetchAccountByName(payload.name, in: context)

        if let existing, let localDate = existing.updatedAt, localDate > updatedAt {
            return false
        }

        let account = existing ?? Account(context: context)
        if account.id == nil {
            account.id = UUID(uuidString: payload.syncId) ?? UUID()
            account.dateCreated = updatedAt
        }
        account.syncId = payload.syncId
        account.name = payload.name
        account.remoteType = payload.type
        account.startingBalance = payload.initialBalance
        if payload.hidden == true {
            account.closedAt = account.closedAt ?? updatedAt
        } else {
            account.closedAt = nil
        }
        if (account.symbol ?? "").isEmpty {
            account.symbol = Self.accountSymbol(for: payload.type)
        }
        account.updatedAt = updatedAt
        return true
    }

    private func applyCategoryChange(_ change: SyncChangeOut, updatedAt: Date, in context: NSManagedObjectContext) -> Bool {
        if change.action == "delete" {
            if let existing = fetchCategory(syncId: change.entity_sync_id, in: context) {
                if let localDate = existing.updatedAt, localDate > updatedAt { return false }
                context.delete(existing)
                return true
            }
            return false
        }

        guard let payload = try? JSONValue.object(change.payload).decodeObject(BeeCountCategoryPayload.self) else {
            return false
        }

        // Skip pure transfer pseudo-categories (Dime represents transfers structurally).
        if payload.kind == "transfer" {
            return false
        }

        let isIncome = payload.kind == "income"
        let existing = fetchCategory(syncId: payload.syncId, in: context)
            ?? fetchUnlinkedCategory(name: payload.name, income: isIncome, in: context)

        if let existing, let localDate = existing.updatedAt, localDate > updatedAt {
            return false
        }

        let category = existing ?? Category(context: context)
        if category.id == nil {
            category.id = UUID(uuidString: payload.syncId) ?? UUID()
            category.dateCreated = updatedAt
        }
        category.syncId = payload.syncId
        category.name = payload.name
        category.income = isIncome
        if let sortOrder = payload.sortOrder {
            category.order = Int64(sortOrder)
        }
        category.remoteIcon = payload.icon
        category.remoteIconType = payload.iconType
        if (category.emoji ?? "").isEmpty || existing == nil {
            category.emoji = BeeCountIconMapper.emoji(for: payload.icon, iconType: payload.iconType, income: isIncome)
        }
        if (category.colour ?? "").isEmpty || existing == nil {
            category.colour = BeeCountIconMapper.color(for: payload.name)
        }
        category.updatedAt = updatedAt
        return true
    }

    private func applyBudgetChange(_ change: SyncChangeOut, updatedAt: Date, in context: NSManagedObjectContext) -> Bool {
        if change.action == "delete" {
            if let b = fetchBudget(syncId: change.entity_sync_id, in: context) {
                if let localDate = b.updatedAt, localDate > updatedAt { return false }
                context.delete(b)
                return true
            }
            if let mb = fetchMainBudget(syncId: change.entity_sync_id, in: context) {
                if let localDate = mb.updatedAt, localDate > updatedAt { return false }
                context.delete(mb)
                return true
            }
            return false
        }

        guard let payload = try? JSONValue.object(change.payload).decodeObject(BeeCountBudgetPayload.self) else {
            return false
        }

        let dimeType = Self.dimeBudgetType(from: payload.period)
        let startDate = Self.budgetStartDate(period: payload.period, startDay: payload.startDay)

        if payload.type == "total" {
            let existing = fetchMainBudget(syncId: payload.syncId, in: context) ?? fetchAnyMainBudget(in: context)
            if !payload.enabled {
                if let existing {
                    context.delete(existing)
                    return true
                }
                return false
            }
            if let existing, let localDate = existing.updatedAt, localDate > updatedAt {
                return false
            }
            let mb = existing ?? MainBudget(context: context)
            if mb.dateCreated == nil {
                mb.dateCreated = updatedAt
            }
            mb.syncId = payload.syncId
            mb.amount = payload.amount
            mb.type = dimeType
            mb.startDate = startDate
            mb.green = true
            mb.updatedAt = updatedAt
            return true
        } else {
            let existing = fetchBudget(syncId: payload.syncId, in: context)
                ?? payload.categoryId.flatMap { fetchCategory(syncId: $0, in: context)?.budget }

            if !payload.enabled {
                if let existing {
                    context.delete(existing)
                    return true
                }
                return false
            }
            if let existing, let localDate = existing.updatedAt, localDate > updatedAt {
                return false
            }
            let budget = existing ?? Budget(context: context)
            if budget.id == nil {
                budget.id = UUID(uuidString: payload.syncId) ?? UUID()
                budget.dateCreated = updatedAt
            }
            budget.syncId = payload.syncId
            budget.amount = payload.amount
            budget.type = dimeType
            budget.startDate = startDate
            budget.green = true
            if let catId = payload.categoryId {
                budget.category = fetchCategory(syncId: catId, in: context)
            }
            budget.updatedAt = updatedAt
            return true
        }
    }

    private func applyTransactionChange(_ change: SyncChangeOut, updatedAt: Date, in context: NSManagedObjectContext) -> Bool {
        if change.action == "delete" {
            let legs = fetchTransactions(matchingSyncOrTransferId: change.entity_sync_id, in: context)
            guard !legs.isEmpty else { return false }
            if let localDate = legs.compactMap(\.updatedAt).max(), localDate > updatedAt {
                return false
            }
            for leg in legs {
                context.delete(leg)
            }
            return true
        }

        guard let payload = try? JSONValue.object(change.payload).decodeObject(BeeCountTransactionPayload.self) else {
            return false
        }

        let date = BeeCountDateCodec.parse(payload.happenedAt) ?? updatedAt
        let (day, month) = Self.dayAndMonth(for: date)
        let currencyCode = (payload.currencyCode ?? mainCurrency).uppercased()

        let existingLegs = fetchTransactions(matchingSyncOrTransferId: payload.syncId, in: context)
        if let localDate = existingLegs.compactMap(\.updatedAt).max(), localDate > updatedAt {
            return false
        }

        if payload.type == "transfer" {
            let transferUUID = UUID(uuidString: payload.syncId) ?? existingLegs.first?.transferID ?? UUID()
            let outgoing = existingLegs.first(where: { !$0.income }) ?? Transaction(context: context)
            let incoming = existingLegs.first(where: { $0.income && $0 !== outgoing }) ?? Transaction(context: context)

            if outgoing.id == nil { outgoing.id = UUID() }
            if incoming.id == nil { incoming.id = UUID() }

            let fromAccount = resolveAccount(syncId: payload.fromAccountId, name: payload.fromAccountName, in: context)
            let toAccount = resolveAccount(syncId: payload.toAccountId, name: payload.toAccountName, in: context)

            for (leg, isIncome, acc) in [(outgoing, false, fromAccount), (incoming, true, toAccount)] {
                leg.transferID = transferUUID
                leg.syncId = payload.syncId
                leg.income = isIncome
                leg.amount = payload.amount
                leg.currencyCode = currencyCode
                leg.date = date
                leg.day = day
                leg.month = month
                leg.note = payload.note ?? ""
                leg.account = acc
                leg.category = nil
                leg.updatedAt = updatedAt
            }

            reconcileAttachments(payload.attachments, on: outgoing, in: context)
            incoming.refreshAttachmentCount()
            return true
        } else {
            // If previously a transfer, remove the extra leg.
            if existingLegs.count > 1 {
                for extra in existingLegs.dropFirst() {
                    context.delete(extra)
                }
            }
            let tx = existingLegs.first ?? Transaction(context: context)
            if tx.id == nil {
                tx.id = UUID(uuidString: payload.syncId) ?? UUID()
            }
            tx.transferID = nil
            tx.syncId = payload.syncId
            tx.income = (payload.type == "income")
            tx.amount = payload.amount
            tx.currencyCode = currencyCode
            tx.date = date
            tx.day = day
            tx.month = month
            tx.note = payload.note ?? ""
            tx.account = resolveAccount(syncId: payload.accountId, name: payload.accountName, in: context)
            if let catId = payload.categoryId, let cat = fetchCategory(syncId: catId, in: context) {
                tx.category = cat
            } else if let catName = payload.categoryName, !catName.isEmpty {
                tx.category = fetchUnlinkedCategory(name: catName, income: tx.income, in: context)
            } else {
                tx.category = nil
            }
            tx.updatedAt = updatedAt

            reconcileAttachments(payload.attachments, on: tx, in: context)
            return true
        }
    }

    // MARK: - Attachment Reconciliation

    func reconcileAttachments(_ refs: [BeeCountAttachmentRef]?, on transaction: Transaction, in context: NSManagedObjectContext) {
        // Explicit nil leaves existing attachments untouched only when absent; empty array [] clears all.
        guard let refs else { return }

        let existing = transaction.orderedAttachments
        var byCloudId: [String: TransactionAttachment] = [:]
        var bySha: [String: TransactionAttachment] = [:]
        for att in existing {
            if let cid = att.cloudFileId, !cid.isEmpty { byCloudId[cid] = att }
            if let sha = att.sha256, !sha.isEmpty { bySha[sha] = att }
        }

        var keptObjectIDs = Set<NSManagedObjectID>()

        for (index, ref) in refs.enumerated() {
            let match = ref.cloudFileId.flatMap { byCloudId[$0] }
                ?? ref.cloudSha256.flatMap { bySha[$0] }

            let att = match ?? TransactionAttachment(context: context)
            if att.id == nil { att.id = UUID() }
            if att.createdAt == nil { att.createdAt = Date.now }
            att.cloudFileId = ref.cloudFileId ?? att.cloudFileId
            att.sha256 = ref.cloudSha256 ?? att.sha256
            att.originalName = ref.originalName ?? ref.fileName
            att.byteSize = ref.fileSize ?? att.byteSize
            att.width = Int32(ref.width ?? Int(att.width))
            att.height = Int32(ref.height ?? Int(att.height))
            att.sortOrder = Int16(ref.sortOrder ?? index)
            att.mimeType = att.mimeType ?? "image/jpeg"
            att.transaction = transaction

            if match == nil {
                att.state = (att.cloudFileId != nil) ? .cloudOnly : .pendingUpload
            } else if att.cloudFileId != nil, att.state != .cloudOnly {
                att.state = .synced
            }

            keptObjectIDs.insert(att.objectID)
        }

        for old in existing where !keptObjectIDs.contains(old.objectID) {
            // Keep locally pending uploads that haven't received a cloudFileId yet.
            if old.cloudFileId != nil || refs.isEmpty {
                context.delete(old)
            }
        }

        transaction.refreshAttachmentCount()
    }

    static func encodeAttachmentRefs(_ attachments: [TransactionAttachment]) -> [BeeCountAttachmentRef] {
        attachments.enumerated().compactMap { index, att in
            guard let cloudId = att.cloudFileId, !cloudId.isEmpty else { return nil }
            let sha = att.sha256
            let generatedName = sha.map { "att_\($0.prefix(8)).jpg" } ?? att.displayFileName
            return BeeCountAttachmentRef(
                fileName: generatedName,
                originalName: att.originalName ?? generatedName,
                fileSize: att.byteSize > 0 ? att.byteSize : nil,
                width: att.width > 0 ? Int(att.width) : nil,
                height: att.height > 0 ? Int(att.height) : nil,
                sortOrder: index,
                cloudFileId: cloudId,
                cloudSha256: sha
            )
        }
    }

    // MARK: - Fetch Helpers

    private func resolveAccount(syncId: String?, name: String?, in context: NSManagedObjectContext) -> Account? {
        if let syncId, let mainSyncId = mainAccountSyncId, syncId == mainSyncId {
            return nil
        }
        if let syncId, let acc = fetchAccount(syncId: syncId, in: context) {
            return acc
        }
        if let name, !name.isEmpty, name.caseInsensitiveCompare(mainAccountName) != .orderedSame {
            return fetchAccountByName(name, in: context)
        }
        return nil
    }

    private func fetchAccount(syncId: String, in context: NSManagedObjectContext) -> Account? {
        let req = NSFetchRequest<Account>(entityName: "Account")
        if let uuid = UUID(uuidString: syncId) {
            req.predicate = NSPredicate(format: "syncId == %@ OR id == %@", syncId, uuid as CVarArg)
        } else {
            req.predicate = NSPredicate(format: "syncId == %@", syncId)
        }
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchAccountByName(_ name: String, in context: NSManagedObjectContext) -> Account? {
        let req = NSFetchRequest<Account>(entityName: "Account")
        req.predicate = NSPredicate(format: "name ==[cd] %@", name)
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchCategory(syncId: String, in context: NSManagedObjectContext) -> Category? {
        let req = NSFetchRequest<Category>(entityName: "Category")
        if let uuid = UUID(uuidString: syncId) {
            req.predicate = NSPredicate(format: "syncId == %@ OR id == %@", syncId, uuid as CVarArg)
        } else {
            req.predicate = NSPredicate(format: "syncId == %@", syncId)
        }
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchUnlinkedCategory(name: String, income: Bool, in context: NSManagedObjectContext) -> Category? {
        let req = NSFetchRequest<Category>(entityName: "Category")
        req.predicate = NSPredicate(format: "name ==[cd] %@ AND income == %@", name, NSNumber(value: income))
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchBudget(syncId: String, in context: NSManagedObjectContext) -> Budget? {
        let req = NSFetchRequest<Budget>(entityName: "Budget")
        if let uuid = UUID(uuidString: syncId) {
            req.predicate = NSPredicate(format: "syncId == %@ OR id == %@", syncId, uuid as CVarArg)
        } else {
            req.predicate = NSPredicate(format: "syncId == %@", syncId)
        }
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchMainBudget(syncId: String, in context: NSManagedObjectContext) -> MainBudget? {
        let req = NSFetchRequest<MainBudget>(entityName: "MainBudget")
        req.predicate = NSPredicate(format: "syncId == %@", syncId)
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    private func fetchAnyMainBudget(in context: NSManagedObjectContext) -> MainBudget? {
        let req = NSFetchRequest<MainBudget>(entityName: "MainBudget")
        req.fetchLimit = 1
        return (try? context.fetch(req))?.first
    }

    func fetchTransactions(matchingSyncOrTransferId syncId: String, in context: NSManagedObjectContext) -> [Transaction] {
        let req = NSFetchRequest<Transaction>(entityName: "Transaction")
        if let uuid = UUID(uuidString: syncId) {
            req.predicate = NSPredicate(format: "transferID == %@ OR syncId == %@ OR id == %@", uuid as CVarArg, syncId, uuid as CVarArg)
        } else {
            req.predicate = NSPredicate(format: "syncId == %@", syncId)
        }
        return (try? context.fetch(req)) ?? []
    }

    private func fetchTransactionUpdatedAt(syncId: String, in context: NSManagedObjectContext) -> Date? {
        fetchTransactions(matchingSyncOrTransferId: syncId, in: context).compactMap(\.updatedAt).max()
    }

    // MARK: - Field Conversions

    static func budgetPeriod(from dimeType: Int16) -> String {
        switch dimeType {
        case 2: return "weekly"
        case 4: return "yearly"
        default: return "monthly"
        }
    }

    static func dimeBudgetType(from period: String) -> Int16 {
        switch period.lowercased() {
        case "weekly": return 2
        case "yearly": return 4
        default: return 3
        }
    }

    static func clampedStartDay(from date: Date?) -> Int {
        guard let date else { return 1 }
        let day = Calendar(identifier: .gregorian).component(.day, from: date)
        return min(28, max(1, day))
    }

    static func budgetStartDate(period: String, startDay: Int) -> Date {
        let cal = Calendar(identifier: .gregorian)
        let now = Date.now
        let clampedDay = min(28, max(1, startDay))
        switch period.lowercased() {
        case "weekly":
            return cal.date(from: cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)) ?? now
        case "yearly":
            var comps = cal.dateComponents([.year], from: now)
            comps.month = 1
            comps.day = 1
            return cal.date(from: comps) ?? now
        default:
            var comps = cal.dateComponents([.year, .month], from: now)
            comps.day = clampedDay
            return cal.date(from: comps) ?? now
        }
    }

    static func dayAndMonth(for date: Date) -> (day: Date, month: Date) {
        let cal = Calendar(identifier: .gregorian)
        let day = cal.date(bySettingHour: 0, minute: 0, second: 0, of: date) ?? date
        let monthComps = cal.dateComponents([.year, .month], from: date)
        let month = cal.date(from: monthComps) ?? date
        return (day, month)
    }

    static func accountSymbol(for type: String) -> String {
        switch type.lowercased() {
        case "bank": return "building.columns"
        case "credit": return "creditcard"
        case "alipay", "wechat": return "iphone"
        case "cash": return "banknote"
        default: return AccountIcons.defaultSymbol
        }
    }
}
