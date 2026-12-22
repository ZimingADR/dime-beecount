//
//  BeeCountSyncCoordinator.swift
//  dime
//
//  Orchestrates two-phase bidirectional sync with self-hosted BeeCount-Cloud:
//  Phase A: batch-exists + upload pending image attachments
//  Phase B: push queued entity changes (account -> category -> budget -> transaction)
//  Phase C: cursor-based pull (using restore_device_id on initial/full rebuild)
//

import CoreData
import Foundation
import Network
import UIKit
import WidgetKit

@MainActor
final class BeeCountSyncCoordinator: ObservableObject {
    static let shared = BeeCountSyncCoordinator()

    enum SyncStatus: Equatable {
        case off
        case idle
        case syncing
        case uploadingAttachments(Int, Int)
        case upToDate
        case error(String)

        var displayText: String {
            switch self {
            case .off: return bcString("sync.status.off")
            case .idle: return bcString("sync.status.idle")
            case .syncing: return bcString("sync.status.syncing")
            case let .uploadingAttachments(done, total): return bcFormat("sync.status.uploading", done, total)
            case .upToDate: return bcString("sync.status.upToDate")
            case .error: return bcString("sync.status.error")
            }
        }
    }

    enum InitialSyncMode {
        case mergeWithBackup
        case replaceLocalWithCloud
    }

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            config.isEnabled = isEnabled
            if isEnabled {
                status = .idle
                scheduleDebouncedSync()
            } else {
                status = .off
            }
        }
    }

    @Published var baseURL: String {
        didSet { config.baseURL = baseURL }
    }

    @Published var selectedLedgerId: String? {
        didSet { config.selectedLedgerId = selectedLedgerId }
    }

    @Published var selectedLedgerName: String? {
        didSet { config.selectedLedgerName = selectedLedgerName }
    }

    @Published var mainAccountSyncId: String? {
        didSet { config.mainAccountSyncId = mainAccountSyncId }
    }

    @Published var wifiOnlyAttachments: Bool {
        didSet { config.wifiOnlyAttachments = wifiOnlyAttachments }
    }

    @Published var autoAttachScannedReceipts: Bool {
        didSet { config.autoAttachScannedReceipts = autoAttachScannedReceipts }
    }

    @Published private(set) var status: SyncStatus
    @Published private(set) var lastError: String?
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var pendingOutboxCount: Int = 0
    @Published private(set) var pendingAttachmentCount: Int = 0
    @Published private(set) var ledgers: [SyncLedgerOut] = []
    @Published private(set) var isLoggedIn: Bool = false
    @Published private(set) var userEmail: String?
    @Published var requires2FA: Bool = false
    @Published var twoFAChallengeToken: String?
    @Published var twoFAAvailableMethods: [String] = []
    @Published private(set) var localCacheBytes: Int64 = 0

    let config: BeeCountSyncConfig
    let tokenStore: TokenStoring
    let outbox: SyncOutboxStore
    let apiClient: BeeCountAPIClient
    let attachmentStore: AttachmentStore

    private var started = false
    private var isSyncing = false
    private var needsFollowUpSync = false
    private var debounceTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var isOnWiFi = true
    private var isOnline = true
    private var inflightThumbnails: [String: Task<String?, Never>] = [:]
    private var inflightOriginals: [String: Task<(filename: String, sha256: String, size: Int64, width: Int32, height: Int32)?, Never>] = [:]

    init(
        config: BeeCountSyncConfig = .shared,
        tokenStore: TokenStoring = KeychainTokenStore.shared,
        outbox: SyncOutboxStore = SyncOutboxStore(),
        apiClient: BeeCountAPIClient? = nil,
        attachmentStore: AttachmentStore = .shared
    ) {
        self.config = config
        self.tokenStore = tokenStore
        self.outbox = outbox
        self.attachmentStore = attachmentStore
        self.apiClient = apiClient ?? BeeCountAPIClient(tokenStore: tokenStore, baseURLProvider: { config.baseURL })

        self.isEnabled = config.isEnabled
        self.baseURL = config.baseURL
        self.selectedLedgerId = config.selectedLedgerId
        self.selectedLedgerName = config.selectedLedgerName
        self.mainAccountSyncId = config.mainAccountSyncId
        self.wifiOnlyAttachments = config.wifiOnlyAttachments
        self.autoAttachScannedReceipts = config.autoAttachScannedReceipts
        self.lastSyncedAt = config.lastSyncedAt
        self.userEmail = tokenStore.userEmail
        self.isLoggedIn = !(tokenStore.accessToken ?? "").isEmpty || !(tokenStore.refreshToken ?? "").isEmpty
        self.status = config.isEnabled ? .idle : .off
        self.pendingOutboxCount = outbox.count
    }

    // MARK: - Lifecycle

    func installHooks() {
        DataController.onLocalSaveCommitted = { [weak self] batch in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.outbox.enqueue(batch: batch)
                self.refreshCounts()
                self.scheduleDebouncedSync()
            }
        }

        AttachmentCloudHooks.downloadThumbnail = { [weak self] fileId, sha256 in
            guard let self else { return nil }
            return await self.ensureThumbnail(fileId: fileId, sha256: sha256)
        }

        AttachmentCloudHooks.downloadOriginal = { [weak self] fileId, sha256 in
            guard let self else { return nil }
            return await self.ensureOriginal(fileId: fileId, sha256: sha256)
        }
    }

    func start() {
        installHooks()
        guard !started else { return }
        started = true

        startNetworkMonitor()
        refreshCounts()

        if isEnabled && isLoggedIn && selectedLedgerId != nil {
            Task {
                await refreshLedgers()
                await syncNow()
            }
        }
    }

    func handleForeground() {
        refreshCounts()
        guard isEnabled && isLoggedIn && selectedLedgerId != nil else { return }
        Task { await syncNow() }
    }

    func disableForICloud() {
        isEnabled = false
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let reconnected = !self.isOnline && online
                self.isOnline = online
                self.isOnWiFi = wifi
                if reconnected && self.isEnabled && self.isLoggedIn && self.selectedLedgerId != nil {
                    await self.syncNow()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.zimingadr.dime.syncNetwork"))
        pathMonitor = monitor
    }

    private func scheduleDebouncedSync() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await syncNow()
        }
    }

    // MARK: - Auth

    func signIn(serverURL: String, email: String, password: String) async throws {
        let normalized = BeeCountSyncConfig.normalizedBaseURL(serverURL)
        guard BeeCountSyncConfig.validatedBaseURL(normalized) != nil else {
            lastError = BeeCountAPIError.invalidBaseURL.errorDescription
            throw BeeCountAPIError.invalidBaseURL
        }
        baseURL = normalized
        lastError = nil

        let device = UIDevice.current
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let response = try await apiClient.login(
            baseURL: normalized,
            email: email,
            password: password,
            deviceName: device.name,
            appVersion: appVersion,
            osVersion: device.systemVersion,
            deviceModel: device.model
        )

        if response.requires_2fa == true, let challenge = response.challenge_token {
            requires2FA = true
            twoFAChallengeToken = challenge
            twoFAAvailableMethods = response.available_methods ?? ["totp", "recovery_code"]
            throw BeeCountAPIError.twoFactorRequired
        }

        requires2FA = false
        twoFAChallengeToken = nil
        isLoggedIn = true
        userEmail = tokenStore.userEmail ?? email
        await refreshLedgers()
    }

    func verify2FA(method: String, code: String) async throws {
        guard let challenge = twoFAChallengeToken else {
            throw BeeCountAPIError.sessionExpired
        }
        lastError = nil
        let response = try await apiClient.verify2FA(
            baseURL: baseURL,
            challengeToken: challenge,
            method: method,
            code: code,
            deviceName: UIDevice.current.name
        )
        requires2FA = false
        twoFAChallengeToken = nil
        isLoggedIn = true
        userEmail = response.user?.email ?? tokenStore.userEmail
        await refreshLedgers()
    }

    func signOut() async {
        await apiClient.logout()
        isLoggedIn = false
        userEmail = nil
        ledgers = []
        requires2FA = false
        twoFAChallengeToken = nil
        status = isEnabled ? .idle : .off
    }

    func refreshLedgers() async {
        guard isLoggedIn else { return }
        do {
            let list = try await apiClient.listLedgers()
            ledgers = list
            if selectedLedgerId == nil, let first = list.first {
                selectedLedgerId = first.ledger_id
                selectedLedgerName = first.displayName
            }
        } catch BeeCountAPIError.sessionExpired {
            isLoggedIn = false
            lastError = BeeCountAPIError.sessionExpired.errorDescription
            status = .error(lastError ?? "")
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Initial Sync & Full Resync

    func performInitialSync(mode: InitialSyncMode) async {
        guard isLoggedIn, let ledgerId = selectedLedgerId, !ledgerId.isEmpty else {
            lastError = bcString("sync.error.noLedger")
            status = .error(lastError ?? "")
            return
        }

        // Always take a local JSON backup first for safety.
        let dataController = DataController.shared
        let backupStore = BackupStore(directory: BackupStore.defaultDirectory)
        _ = try? backupStore.write(from: dataController.container.viewContext)

        if mode == .replaceLocalWithCloud {
            clearLocalSyncedEntities(in: dataController)
            outbox.clear()
        }

        config.resetCursorForFullResync()
        if !isEnabled {
            isEnabled = true
        }

        // First pull remote changes using restore_device_id so existing categories/accounts can merge.
        await syncNow(forcePullRestore: true)

        if mode == .mergeWithBackup {
            enqueueAllLocalEntities(in: dataController.container.viewContext)
            await syncNow()
        }
    }

    private func clearLocalSyncedEntities(in dataController: DataController) {
        let context = dataController.container.viewContext
        dataController.isApplyingRemoteSync = true
        defer { dataController.isApplyingRemoteSync = false }

        for entityName in ["TransactionAttachment", "Transaction", "Budget", "MainBudget", "Category", "Account"] {
            let req = NSFetchRequest<NSManagedObject>(entityName: entityName)
            let objects = (try? context.fetch(req)) ?? []
            for obj in objects {
                context.delete(obj)
            }
        }
        try? context.save()
        attachmentStore.scheduleCleanup(in: dataController.container)
    }

    private func enqueueAllLocalEntities(in context: NSManagedObjectContext) {
        let now = Date.now

        let accounts = (try? context.fetch(NSFetchRequest<Account>(entityName: "Account"))) ?? []
        for acc in accounts {
            outbox.enqueue(kind: .account, syncId: acc.resolvedSyncId, action: .upsert, updatedAt: acc.updatedAt ?? now)
        }

        let categories = (try? context.fetch(NSFetchRequest<Category>(entityName: "Category"))) ?? []
        for cat in categories {
            outbox.enqueue(kind: .category, syncId: cat.resolvedSyncId, action: .upsert, updatedAt: cat.updatedAt ?? now)
        }

        let budgets = (try? context.fetch(NSFetchRequest<Budget>(entityName: "Budget"))) ?? []
        for b in budgets {
            outbox.enqueue(kind: .budget, syncId: b.resolvedSyncId, action: .upsert, updatedAt: b.updatedAt ?? now)
        }

        let mainBudgets = (try? context.fetch(NSFetchRequest<MainBudget>(entityName: "MainBudget"))) ?? []
        for mb in mainBudgets {
            outbox.enqueue(kind: .mainBudget, syncId: mb.resolvedSyncId, action: .upsert, updatedAt: mb.updatedAt ?? now)
        }

        let transactions = (try? context.fetch(NSFetchRequest<Transaction>(entityName: "Transaction"))) ?? []
        var seen = Set<String>()
        for tx in transactions {
            let sid = tx.resolvedSyncId
            guard seen.insert(sid).inserted else { continue }
            outbox.enqueue(kind: .transaction, syncId: sid, action: .upsert, updatedAt: tx.updatedAt ?? now, isTransfer: tx.transferID != nil)
        }

        if context.hasChanges {
            let dc = DataController.shared
            dc.isApplyingRemoteSync = true
            try? context.save()
            dc.isApplyingRemoteSync = false
        }
        refreshCounts()
    }

    // MARK: - Two-Phase Sync Execution

    func syncNow(forcePullRestore: Bool = false) async {
        guard isEnabled else {
            status = .off
            return
        }
        guard isLoggedIn else {
            status = .error(bcString("sync.error.notLoggedIn"))
            lastError = bcString("sync.error.notLoggedIn")
            return
        }
        guard let ledgerId = selectedLedgerId, !ledgerId.isEmpty else {
            status = .error(bcString("sync.error.noLedger"))
            lastError = bcString("sync.error.noLedger")
            return
        }
        guard DataController.shared.storeActivity == .ready else {
            status = .idle
            return
        }

        if isSyncing {
            needsFollowUpSync = true
            return
        }

        isSyncing = true
        lastError = nil
        status = .syncing

        defer {
            isSyncing = false
            refreshCounts()
            if needsFollowUpSync {
                needsFollowUpSync = false
                Task { await self.syncNow() }
            }
        }

        let dataController = DataController.shared
        let mainCurrency = AppStorageDefaults.shared.string(forKey: "currency") ?? Locale.current.currencyCode ?? "USD"
        let mainAccountName = MainAccount.name

        do {
            // Ensure Main Account mapping exists when pushing transactions without an Account object.
            if mainAccountSyncId == nil || mainAccountSyncId?.isEmpty == true {
                let generatedMainId = UUID().uuidString
                mainAccountSyncId = generatedMainId
                let bootstrapMapper = EntityMapper(
                    ledgerId: ledgerId,
                    mainCurrency: mainCurrency,
                    mainAccountSyncId: generatedMainId,
                    mainAccountName: mainAccountName
                )
                if let mainChange = bootstrapMapper.makeMainAccountSyntheticChange(syncId: generatedMainId) {
                    _ = try await apiClient.pushChanges(deviceId: tokenStore.deviceId, changes: [mainChange])
                }
            }

            let mapper = EntityMapper(
                ledgerId: ledgerId,
                mainCurrency: mainCurrency,
                mainAccountSyncId: mainAccountSyncId,
                mainAccountName: mainAccountName
            )

            // Phase A: Upload pending image attachments (respecting Wi-Fi preference).
            if !wifiOnlyAttachments || isOnWiFi {
                try await uploadPendingAttachments(ledgerId: ledgerId, in: dataController)
            }

            // Phase B: Push queued business changes in dependency order.
            try await pushPendingOutbox(mapper: mapper, in: dataController)

            // Phase C: Pull remote changes from cursor.
            try await pullRemoteChanges(mapper: mapper, forceRestore: forcePullRestore, in: dataController)

            let now = Date.now
            config.lastSyncedAt = now
            config.hasCompletedInitialSync = true
            lastSyncedAt = now
            status = .upToDate
            WidgetCenter.shared.reloadAllTimelines()
        } catch BeeCountAPIError.sessionExpired {
            isLoggedIn = false
            let msg = BeeCountAPIError.sessionExpired.errorDescription ?? "Session expired"
            lastError = msg
            status = .error(msg)
        } catch {
            let msg = error.localizedDescription
            lastError = msg
            status = .error(msg)
        }
    }

    private func uploadPendingAttachments(ledgerId: String, in dataController: DataController) async throws {
        let context = dataController.container.viewContext
        let request = NSFetchRequest<TransactionAttachment>(entityName: "TransactionAttachment")
        request.predicate = NSPredicate(
            format: "(cloudFileId == nil OR cloudFileId == '') AND (uploadState == %d OR uploadState == %d)",
            AttachmentUploadState.pendingUpload.rawValue,
            AttachmentUploadState.failed.rawValue
        )
        let pending = ((try? context.fetch(request)) ?? []).filter { !$0.isDeleted }
        guard !pending.isEmpty else { return }

        // 1. Batch-check SHA-256 deduplication on the server.
        let uniqueShas = Array(Set(pending.compactMap(\.sha256).filter { !$0.isEmpty }))
        var existingBySha: [String: String] = [:]
        if !uniqueShas.isEmpty {
            let checkItems = (try? await apiClient.batchExistsAttachments(ledgerId: ledgerId, sha256List: uniqueShas)) ?? []
            for item in checkItems where item.exists {
                if let fid = item.file_id, !fid.isEmpty {
                    existingBySha[item.sha256] = fid
                }
            }
        }

        // 2. Assign reused IDs or upload new binaries.
        let total = pending.count
        for (idx, att) in pending.enumerated() {
            status = .uploadingAttachments(idx + 1, total)

            if let sha = att.sha256, let reusedId = existingBySha[sha] {
                markAttachmentSynced(att, cloudFileId: reusedId, sha256: sha, in: dataController)
                enqueueParentTransaction(of: att)
                continue
            }

            guard let data = attachmentStore.originalData(filename: att.localFilename) else {
                dataController.isApplyingRemoteSync = true
                att.state = .failed
                try? context.save()
                dataController.isApplyingRemoteSync = false
                continue
            }

            dataController.isApplyingRemoteSync = true
            att.state = .uploading
            try? context.save()
            dataController.isApplyingRemoteSync = false

            do {
                let uploaded = try await apiClient.uploadAttachment(
                    ledgerId: ledgerId,
                    data: data,
                    fileName: att.displayFileName,
                    mimeType: att.mimeType ?? "image/jpeg"
                )
                existingBySha[uploaded.sha256] = uploaded.file_id
                markAttachmentSynced(att, cloudFileId: uploaded.file_id, sha256: uploaded.sha256, in: dataController)
                enqueueParentTransaction(of: att)
            } catch {
                dataController.isApplyingRemoteSync = true
                att.state = .failed
                try? context.save()
                dataController.isApplyingRemoteSync = false
                throw error
            }
        }
    }

    private func markAttachmentSynced(_ att: TransactionAttachment, cloudFileId: String, sha256: String, in dataController: DataController) {
        dataController.isApplyingRemoteSync = true
        att.cloudFileId = cloudFileId
        att.sha256 = sha256
        att.state = .synced
        try? dataController.container.viewContext.save()
        dataController.isApplyingRemoteSync = false
    }

    private func enqueueParentTransaction(of att: TransactionAttachment) {
        guard let tx = att.transaction, !tx.isDeleted else { return }
        outbox.enqueue(
            kind: .transaction,
            syncId: tx.resolvedSyncId,
            action: .upsert,
            updatedAt: tx.updatedAt ?? Date.now,
            isTransfer: tx.transferID != nil
        )
    }

    private func pushPendingOutbox(mapper: EntityMapper, in dataController: DataController) async throws {
        let context = dataController.container.viewContext
        let ordered = outbox.allOrdered()
        guard !ordered.isEmpty else { return }

        var payloadBatch: [(OutboxItem, SyncChangeIn)] = []
        var staleIds: [String] = []

        for item in ordered {
            if item.kind == .transaction, item.action == .upsert,
               mapper.hasUnuploadedAttachments(forTransactionSyncId: item.syncId, in: context) {
                // Defer transaction push until all its photos have cloudFileIds.
                continue
            }
            if let change = mapper.makeChange(for: item, in: context) {
                payloadBatch.append((item, change))
            } else {
                staleIds.append(item.id)
            }
        }

        outbox.remove(ids: staleIds)
        guard !payloadBatch.isEmpty else { return }

        let chunkSize = 200
        for start in stride(from: 0, to: payloadBatch.count, by: chunkSize) {
            let chunk = Array(payloadBatch[start..<min(start + chunkSize, payloadBatch.count)])
            let response = try await apiClient.pushChanges(
                deviceId: tokenStore.deviceId,
                changes: chunk.map(\.1)
            )

            var acceptedIds: [String] = []
            var winners: [SyncChangeOut] = []

            if let results = response.results, results.count == chunk.count {
                for (pair, result) in zip(chunk, results) {
                    switch result.status {
                    case "accepted":
                        acceptedIds.append(pair.0.id)
                    case "conflict":
                        acceptedIds.append(pair.0.id)
                        if let winner = result.winner {
                            winners.append(winner)
                        }
                    default:
                        outbox.markFailure(id: pair.0.id, reason: result.reason ?? "rejected")
                    }
                }
            } else if response.rejected == 0 {
                acceptedIds = chunk.map { $0.0.id }
            }

            outbox.remove(ids: acceptedIds)

            if !winners.isEmpty {
                applyChangesLocally(winners, mapper: mapper, in: dataController)
            }
        }
    }

    private func pullRemoteChanges(mapper: EntityMapper, forceRestore: Bool, in dataController: DataController) async throws {
        var cursor = config.pullCursor
        let isRestore = forceRestore || cursor == 0

        while true {
            let response = try await apiClient.pullChanges(
                since: cursor,
                limit: 1000,
                deviceId: tokenStore.deviceId,
                isRestore: isRestore
            )

            if !response.changes.isEmpty {
                // Ensure dependency ordering when applying remote batch.
                let ordered = response.changes.sorted { lhs, rhs in
                    let pL = Self.remotePriority(lhs.entity_type)
                    let pR = Self.remotePriority(rhs.entity_type)
                    if pL != pR { return pL < pR }
                    return lhs.change_id < rhs.change_id
                }
                applyChangesLocally(ordered, mapper: mapper, in: dataController)
            }

            cursor = max(cursor, response.server_cursor)
            config.pullCursor = cursor

            if !response.has_more {
                break
            }
        }
    }

    private func applyChangesLocally(_ changes: [SyncChangeOut], mapper: EntityMapper, in dataController: DataController) {
        let context = dataController.container.viewContext
        dataController.isApplyingRemoteSync = true
        defer { dataController.isApplyingRemoteSync = false }

        var changedAny = false
        for change in changes {
            if mapper.applyRemoteChange(change, in: context) {
                changedAny = true
            }
        }
        if changedAny && context.hasChanges {
            try? context.save()
        }
    }

    private static func remotePriority(_ entityType: String) -> Int {
        switch entityType {
        case "account": return 0
        case "category": return 1
        case "budget": return 2
        case "transaction": return 3
        default: return 4
        }
    }

    // MARK: - On-Demand Attachment Downloads

    func ensureThumbnail(fileId: String, sha256: String?) async -> String? {
        let preferredKey = sha256 ?? fileId
        let expectedFilename = preferredKey.hasSuffix(".jpg") ? preferredKey : "\(preferredKey).jpg"
        if attachmentStore.hasThumbnailFile(filename: expectedFilename) {
            return expectedFilename
        }
        if let existing = inflightThumbnails[fileId] {
            return await existing.value
        }

        let task = Task<String?, Never> {
            guard isLoggedIn else { return nil }
            do {
                let data = try await apiClient.downloadAttachment(fileId: fileId, thumbnail: true)
                let saved = try attachmentStore.saveDownloadedData(data, preferredKey: preferredKey, isThumbnail: true)
                await MainActor.run {
                    self.updateAttachmentFilename(cloudFileId: fileId, filename: saved.filename, isThumbnail: true)
                }
                return saved.filename
            } catch {
                return nil
            }
        }
        inflightThumbnails[fileId] = task
        defer { inflightThumbnails.removeValue(forKey: fileId) }
        return await task.value
    }

    func ensureOriginal(fileId: String, sha256: String?) async -> (filename: String, sha256: String, size: Int64, width: Int32, height: Int32)? {
        let preferredKey = sha256 ?? fileId
        let expectedFilename = preferredKey.hasSuffix(".jpg") ? preferredKey : "\(preferredKey).jpg"
        if attachmentStore.hasOriginalFile(filename: expectedFilename),
           let data = attachmentStore.originalData(filename: expectedFilename),
           let image = attachmentStore.loadOriginal(filename: expectedFilename) {
            return (expectedFilename, sha256 ?? AttachmentStore.sha256Hex(data), Int64(data.count), Int32(image.size.width.rounded()), Int32(image.size.height.rounded()))
        }
        if let existing = inflightOriginals[fileId] {
            return await existing.value
        }

        let task = Task<(filename: String, sha256: String, size: Int64, width: Int32, height: Int32)?, Never> {
            guard isLoggedIn else { return nil }
            do {
                let data = try await apiClient.downloadAttachment(fileId: fileId, thumbnail: false)
                let saved = try attachmentStore.saveDownloadedData(data, preferredKey: preferredKey, isThumbnail: false)
                await MainActor.run {
                    self.updateAttachmentFilename(cloudFileId: fileId, filename: saved.filename, isThumbnail: false, sha256: saved.sha256, size: saved.size, width: saved.width, height: saved.height)
                }
                return saved
            } catch {
                return nil
            }
        }
        inflightOriginals[fileId] = task
        defer { inflightOriginals.removeValue(forKey: fileId) }
        return await task.value
    }

    private func updateAttachmentFilename(
        cloudFileId: String,
        filename: String,
        isThumbnail: Bool,
        sha256: String? = nil,
        size: Int64? = nil,
        width: Int32? = nil,
        height: Int32? = nil
    ) {
        let dc = DataController.shared
        let context = dc.container.viewContext
        let req = NSFetchRequest<TransactionAttachment>(entityName: "TransactionAttachment")
        req.predicate = NSPredicate(format: "cloudFileId == %@", cloudFileId)
        let rows = (try? context.fetch(req)) ?? []
        guard !rows.isEmpty else { return }

        dc.isApplyingRemoteSync = true
        for row in rows {
            if isThumbnail {
                row.thumbnailFilename = filename
            } else {
                row.localFilename = filename
                row.thumbnailFilename = filename
                if let sha256 { row.sha256 = sha256 }
                if let size { row.byteSize = size }
                if let width { row.width = width }
                if let height { row.height = height }
                if row.state == .cloudOnly {
                    row.state = .synced
                }
            }
        }
        try? context.save()
        dc.isApplyingRemoteSync = false
        refreshCounts()
    }

    // MARK: - Counts & Cache

    func refreshCounts() {
        pendingOutboxCount = outbox.count
        let context = DataController.shared.container.viewContext
        let req = NSFetchRequest<TransactionAttachment>(entityName: "TransactionAttachment")
        req.predicate = NSPredicate(
            format: "(cloudFileId == nil OR cloudFileId == '') AND (uploadState == %d OR uploadState == %d)",
            AttachmentUploadState.pendingUpload.rawValue,
            AttachmentUploadState.failed.rawValue
        )
        pendingAttachmentCount = (try? context.count(for: req)) ?? 0
        localCacheBytes = attachmentStore.diskUsageBytes()
    }

    func clearSyncedOriginalCache() -> Int64 {
        let freed = attachmentStore.clearSyncedOriginalCache(in: DataController.shared.container.viewContext)
        refreshCounts()
        return freed
    }
}
