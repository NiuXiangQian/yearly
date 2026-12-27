import SwiftUI
import Photos
@MainActor protocol UploadBackgroundExecution: AnyObject {
    func begin(expiration: @escaping @MainActor () -> Void)
    func end()
}

@MainActor final class UploadQueue: ObservableObject {
    typealias PrepareOriginals = @Sendable (UploadItem, UploadStore, Bool, @escaping PhotoOriginals.Progress) async throws -> UploadItem

    private enum Work {
        case upload, localPreparation, iCloudPreparation

        var waitingPhase: UploadPhase {
            switch self {
            case .upload: return .queued
            case .localPreparation: return .selected
            case .iCloudPreparation: return .waitingForICloud
            }
        }
    }

    struct BatchDraft: Equatable {
        var name = ""
        var profileIDs: Set<Int> = []
        var useArchiveDate = false
        var archiveDate = Date()
        var permissions = UploadPermissions()
        var uploadWhilePreparing = false
    }

    struct BatchProgress: Equatable {
        let bytes: ByteProgress
        let completed: Int
        let total: Int
    }

    enum BackgroundUpdate: Equatable {
        case progress(BatchProgress, estimate: String? = nil)
        case waiting(remaining: Int, progress: BatchProgress)
        case finished(completed: Int, interrupted: Int)
    }

    private struct Worker {
        let work: Work
        let task: Task<Void, Never>
        var verifyingFinalResource = false
        var verificationStartedAt: ContinuousClock.Instant?
    }
    struct Preparation {
        let bytesRead: Int64
        let iCloudFraction: Double?
        let bytesPerSecond: Double
        let sampledAt: Date
        let startedAt: Date
    }

    @Published private(set) var items: [UploadItem] = []
    @Published private(set) var batchDraft = BatchDraft()
    @Published var error = ""
    var running: Bool { !workers.isEmpty || !closingBatches.isEmpty }
    @Published private var inFlightBytes: [UUID: Int64] = [:]
    @Published private var uploadActivities: [UUID: Set<UploadActivity>] = [:]
    private var uploadTiming = UploadTiming()
    var uploadRate: Double? { uploadTiming.bytesPerSecond() }
    @Published private(set) var preparations: [UUID: Preparation] = [:]
    @Published private(set) var preparationsWaitingForSpace: Set<UUID> = []
    var uploadGroup: Set<UUID> { confirmedUploadIDs { $0.inUploadBatch == true } }
    private var hasBackgroundRetryExecution = false
    var scheduleBackgroundWake: ((Date?) -> Void)?
    private var store: UploadStore?
    private var workers: [UUID: Worker] = [:]
    private var closingBatches: Set<UUID> = []
    private var uploadWorkerCount: Int { workers.values.filter { $0.work == .upload }.count }
    private var suspended = true
    private var deferredForBackgroundExecution = false
    private var retryWake: Task<Void, Never>?
    private var preparationSpaceWake: Task<Void, Never>?
    private var retryWakeDate: Date?
    private var backgroundRecoveryDate: Date?
    private let retryDelay: (Int) -> TimeInterval
    private var pendingResumes: Set<UUID> = []
    private var site: SiteOrigin?
    private weak var session: NativeSession?
    private var configuredOwnerID: Int?
    private var preferences: UploadPreferences?

    private var activeServices: [UUID: UploadAPI] = [:]
    private var inBackground = false
    private var preparingForBackground = false
    private var recoveredTransferCleanup: Task<Void, Never>?
    private var backgroundBatch: Set<UUID> = []
    private var lastBackgroundProgress: (update: BackgroundUpdate, sentAt: ContinuousClock.Instant)?
    private var pendingBackgroundProgress: Task<Void, Never>?
    private let backgroundExecution: UploadBackgroundExecution?
    private let backgroundTransport: BackgroundUploadTransport?
    private let reportBackgroundUpdate: @MainActor (BackgroundUpdate) -> Void
    private let prepareOriginals: PrepareOriginals
    private let serviceFactory: @MainActor (NativeSession, Int, BackgroundUploadTransport?) -> UploadAPI

    init(store suppliedStore: UploadStore? = nil, backgroundExecution: UploadBackgroundExecution? = nil,
         backgroundTransport: BackgroundUploadTransport? = nil,
         reportBackgroundUpdate: @escaping @MainActor (BackgroundUpdate) -> Void = { _ in },
         retryDelay: @escaping (Int) -> TimeInterval = UploadRetry.delay,
         prepareOriginals: @escaping PrepareOriginals = { item, store, allowICloud, progress in
             try await PhotoOriginals.prepare(item, store: store, allowICloud: allowICloud, progress: progress)
         },
         serviceFactory: @escaping @MainActor (NativeSession, Int, BackgroundUploadTransport?) -> UploadAPI = { session, owner, transport in
             session.uploadAPI(ownerID: owner, backgroundTransport: transport)
         }) {
        self.backgroundExecution = backgroundExecution
        self.backgroundTransport = backgroundExecution == nil ? nil : (backgroundTransport ?? .shared)
        self.reportBackgroundUpdate = reportBackgroundUpdate
        self.retryDelay = retryDelay
        self.prepareOriginals = prepareOriginals
        self.serviceFactory = serviceFactory
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let store = try suppliedStore ?? UploadStore(directory: root.appendingPathComponent("NativeUploads", isDirectory: true))
            var restored = try store.load(resumeActiveWork: backgroundExecution != nil)
            // Preserve the identity of work already in flight before settling notifications.
            for index in restored.indices where restored[index].confirmation == nil {
                if let batch = restored[index].notificationBatch {
                    restored[index].confirmation = UploadConfirmation(id: batch.id, order: 0)
                }
            }
            if backgroundExecution != nil {
                let interrupted = restored.indices.filter { index in
                    let item = restored[index]
                    return item.phase == .failed && !item.requestStarted && item.resources.isEmpty &&
                        OriginalSpaceRequired.previousFailureMessages.contains(item.message)
                }
                for index in interrupted {
                    restored[index].phase = .selected
                    restored[index].minimumPreparationBytes = max(1, restored[index].sourceByteCount ?? 0)
                    restored[index].message = ""
                }
                if !interrupted.isEmpty { try? store.save(restored) }
            }
            items = restored
            self.store = store
            for item in items where item.isTerminal && !item.canRestoreSelection { try? store.removeFiles(item.id) }
        } catch {
            self.error = "无法读取上传队列，已停止写入以保护缓存：\(error.localizedDescription)"
        }
    }
    func configure(session: NativeSession) {
        let ownerID = session.account?.id
        let changed = self.session !== session || configuredOwnerID != ownerID
        if changed, configuredOwnerID != nil {
            backgroundBatch = []
            resetBackgroundProgress()
            pauseAll()
        }
        configuredOwnerID = ownerID
        self.site = session.site
        self.session = session
        if changed {
            preferences = ownerID.map { UploadPreferences(site: session.site, ownerID: $0) }
            let name = preferences?.batchNameDraft ?? UploadItem.commonBatchName(in:
                items(for: session).filter { !$0.isTerminal && ($0.confirmed || $0.requestStarted) }
            ) ?? ""
            batchDraft = BatchDraft(name: name, profileIDs: preferences?.selectedProfiles ?? [])
            preferences?.batchNameDraft = name
            resetCompletedBatchDraft()
        }
        if changed { finishSettledBatches() }
        guard changed, backgroundExecution != nil, session.canEdit else { return }
        if uploadGroup.isEmpty {
            let unfinished = confirmedUploadIDs { $0.phase.canPause || $0.phase == .paused || $0.awaitsOriginalApproval }
            if !unfinished.isEmpty {
                let confirmations = Set(items.filter { unfinished.contains($0.id) }.compactMap { $0.confirmation?.id })
                let restored = confirmedUploadIDs {
                    unfinished.contains($0.id) || ($0.confirmation.map { confirmations.contains($0.id) } ?? false)
                }
                for index in items.indices where restored.contains(items[index].id) { items[index].inUploadBatch = true }
                do { try persist() } catch { return }
            }
        }
        if items(for: session).contains(where: { $0.phase == .queued || $0.phase.isPendingPreparation }) {
            suspended = false
            start()
        }
    }

    func items(for session: NativeSession) -> [UploadItem] {
        guard let ownerID = session.account?.id else { return [] }
        let address = session.site.url.absoluteString
        return items.filter { $0.site == address && $0.ownerID == ownerID }
    }

    func updateBatchDraft(_ draft: BatchDraft) {
        guard draft != batchDraft else { return }
        // Edits after confirmation belong to the next submission.
        preferences?.submittedDraftIDs = []
        if draft.name != batchDraft.name { preferences?.batchNameDraft = draft.name }
        if draft.profileIDs != batchDraft.profileIDs { preferences?.saveProfiles(draft.profileIDs) }
        batchDraft = draft
    }

    func refreshBatchProfiles(validIDs: Set<Int>) {
        let selected = batchDraft.profileIDs.intersection(validIDs)
        guard selected != batchDraft.profileIDs else { return }
        preferences?.saveProfiles(selected)
        batchDraft.profileIDs = selected
    }

    private func resetCompletedBatchDraft() {
        guard let preferences else { return }
        let submittedIDs = preferences.submittedDraftIDs
        guard !submittedIDs.isEmpty else { return }
        let completed = items.lazy.filter { submittedIDs.contains($0.id) && ($0.phase == .complete || $0.phase == .skipped) }
        guard completed.count == submittedIDs.count else { return }
        preferences.batchNameDraft = ""
        preferences.saveProfiles([])
        preferences.submittedDraftIDs = []
        batchDraft = BatchDraft()
    }

    func clearDuplicateRecords(for session: NativeSession) throws {
        guard let store else { throw UploadFailure(message: "队列存储不可用。") }
        let ids = Set(items(for: session).filter(\.hasVisibleDuplicateRecord).map(\.id))
        var updated = items
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].duplicateRecordCleared = true
        }
        try store.save(updated)
        items = updated
    }

    var activeConfirmedUploadIDs: Set<UUID> {
        confirmedUploadIDs {
            $0.phase.canPause || pendingResumes.contains($0.id)
        }
    }

    var pausedConfirmedUploadIDs: Set<UUID> {
        confirmedUploadIDs { $0.phase == .paused && !pendingResumes.contains($0.id) }
    }

    private func confirmedUploadIDs(where matches: (UploadItem) -> Bool) -> Set<UUID> {
        guard let site, let ownerID = configuredOwnerID else { return [] }
        let address = site.url.absoluteString
        return Set(items.compactMap { item in
            guard item.site == address, item.ownerID == ownerID, item.confirmed, matches(item) else { return nil }
            return item.id
        })
    }

    func uploadStatus(for item: UploadItem) -> String {
        uploadActivity(for: [item])?.rawValue ?? item.phase.label
    }

    func uploadActivity(for items: [UploadItem]) -> UploadActivity? {
        let stages = Set(items.flatMap { uploadActivities[$0.id] ?? [] })
        if stages.contains(.transferring) { return .transferring }
        return UploadActivity.allCases.first(where: stages.contains)
    }

    func uploadEstimate(for ids: Set<UUID>, at now: ContinuousClock.Instant = .now) -> String? {
        let pending = items.filter { ids.contains($0.id) && $0.confirmed && !$0.isTerminal }
        let uploadable = pending.filter { $0.phase == .uploading || ($0.phase == .queued && $0.retry == nil) }
        guard uploadable.contains(where: { $0.phase == .uploading }) else { return nil }
        let bytes = uploadable.reduce(0) { $0 + $1.size - bytesSent($1) }
        let seconds: Double?
        if bytes > 0 {
            seconds = uploadTiming.remainingTime(bytes: bytes, at: now)
        } else {
            let verificationStarts = uploadable.compactMap { item in
                workers[item.id]?.verifyingFinalResource == true ? workers[item.id]?.verificationStartedAt : nil
            }
            guard verificationStarts.count == uploadable.count, let latest = verificationStarts.max() else { return nil }
            seconds = uploadTiming.remainingVerificationTime(since: latest, at: now)
        }
        guard let seconds else { return nil }
        let duration = ByteProgress.remainingTimeLabel(seconds)
        return uploadable.count == pending.count ? "预计剩余 \(duration)" : "可上传文件预计剩余 \(duration)"
    }

    private func setUploadActivity(_ stages: Set<UploadActivity>?, for id: UUID) {
        guard uploadActivities[id] != stages else { return }
        let now = ContinuousClock.now
        if stages?.contains(.verifyingFile) == true, workers[id]?.verificationStartedAt == nil {
            workers[id]?.verificationStartedAt = now
        }
        uploadActivities[id] = stages
        uploadTiming.setTransferring(uploadActivities.values.contains { $0.contains(.transferring) }, at: now)
    }

    func bytesSent(_ item: UploadItem) -> Int64 {
        let inFlight = item.phase == .uploading ? inFlightBytes[item.id] ?? 0 : 0
        return min(item.size, item.uploadedBytes + inFlight)
    }

    func batchProgress(for ids: Set<UUID>) -> BatchProgress {
        var sent: Int64 = 0
        var expected: Int64? = 0
        var completed = 0
        var total = 0
        for item in items where ids.contains(item.id) && item.confirmed && item.phase != .cancelled {
            total += 1
            if item.phase == .complete || item.phase == .skipped { completed += 1 }
            if item.phase == .skipped { continue }
            sent += bytesSent(item)
            let size = item.resources.isEmpty ? item.sourceByteCount : item.size
            if let sum = expected, let size { expected = sum + size }
            else { expected = nil }
        }
        return BatchProgress(bytes: ByteProgress(processed: sent, total: expected), completed: completed, total: total)
    }

    func setBackgroundRetryExecution(_ active: Bool) {
        hasBackgroundRetryExecution = active
        if active {
            backgroundExecution?.end()
            resumeDeferredWork()
        } else {
            beginBackgroundExecution()
            updateBackgroundWake()
        }
    }

    func previewFile(for item: UploadItem, role: String = "original") -> URL? {
        guard let resource = item.resources.first(where: { $0.role == role }),
              let url = try? store?.file(resource, itemID: item.id),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    private func persist() throws {
        guard let store else { throw UploadFailure(message: "队列存储不可用。") }
        do { try store.save(items) }
        catch {
            suspended = true
            workers.values.forEach { $0.task.cancel() }
            updateRetryWake(at: nil)
            updateBackgroundWake()
            self.error = "无法保存任务状态，上传已暂停：\(error.localizedDescription)"
            throw error
        }
    }
    func add(identifiers: [String], account: UploadAccount) async {
        guard let site, store != nil, session?.account?.id == account.id, session?.canEdit == true else { return }
        let added = await Task.detached(priority: .userInitiated) {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
            var byID: [String: PHAsset] = [:]
            assets.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
            return identifiers.map { identifier in
                let asset = byID[identifier]
                let selection = asset.flatMap { try? PhotoOriginals.selection(for: $0) }
                var item = UploadItem(assetIdentifier: identifier, site: site.url.absoluteString, ownerID: account.id,
                                      name: selection?.resources.first?.originalFilename ?? "无法访问的照片",
                                      mediaType: asset?.mediaSubtypes.contains(.photoLive) == true ? "live_photo" : asset?.mediaType == .video ? "video" : "photo")
                item.photoKitDate = asset?.creationDate
                item.sourceByteCount = selection.flatMap { PhotoOriginals.totalSize($0.sizes) }
                return item
            }
        }.value
        guard self.site?.url == site.url, session?.account?.id == account.id, session?.canEdit == true else { return }
        let pending = items.filter { $0.site == site.url.absoluteString && $0.ownerID == account.id && !$0.isTerminal }
        var known = Dictionary(pending.map { ($0.assetIdentifier, $0.id) }, uniquingKeysWith: { first, _ in first })
        let selections = added.map { selection in
            var item = selection
            if let originalID = known[item.assetIdentifier] {
                item.skipDuplicate(of: originalID)
            } else {
                known[item.assetIdentifier] = item.id
            }
            return item
        }
        items.append(contentsOf: selections)
        do { try persist(); suspended = false; start() } catch { }
    }
    func addSharedMedia(_ source: SharedPhotoImport.Source) async throws -> UUID {
        guard let site, let store, let session, session.canEdit, let ownerID = session.account?.id else {
            throw UploadFailure(message: "请先在「\(AppConfiguration.displayName)」登录有上传权限的账号。")
        }
        let preparation = Task.detached(priority: .utility) {
            try await SharedPhotoImport.prepare(source, site: site, ownerID: ownerID, store: store)
        }
        let item = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        do {
            try Task.checkCancellation()
            guard self.site?.url == site.url, session.account?.id == ownerID else { throw CancellationError() }
            items.append(item)
            try persist()
            return item.id
        } catch {
            items.removeAll { $0.id == item.id }
            try? store.removeFiles(item.id)
            throw error
        }
    }
    func sharedPreviewFile(_ id: UUID) -> URL? {
        guard let item = items.first(where: { $0.id == id }), let resource = item.resources.first else { return nil }
        return try? store?.file(resource, itemID: id)
    }

    func confirmDraft(ids: Set<UUID>, includePreparing: Bool) {
        let draft = batchDraft
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        confirm(ids: ids, childIDs: Array(draft.profileIDs), batchName: draft.name,
                archiveDate: draft.useArchiveDate ? formatter.string(from: draft.archiveDate) : nil,
                permissions: draft.permissions, includePreparing: includePreparing, fromBatchDraft: true)
    }

    func confirm(ids: Set<UUID>, childIDs: [Int], batchName: String, archiveDate: String?,
                 permissions: UploadPermissions = .init(), includePreparing: Bool = false, fromBatchDraft: Bool = false) {
        guard let session, session.canEdit, let ownerID = session.account?.id else { return }
        let batchName = batchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard batchName.unicodeScalars.count <= 255 else { error = "批次名称最多 255 个字符，请缩短后上传。"; return }
        let targets = items.indices.filter { index in
            let item = items[index]
            guard ids.contains(item.id), item.ownerID == ownerID, item.site == session.site.url.absoluteString else { return false }
            return (item.phase == .ready && !item.awaitsOriginalApproval) ||
                (includePreparing && item.phase.needsPreparation && !item.confirmed)
        }
        guard !targets.isEmpty else { return }
        let batch = UploadNotificationBatch(id: UUID(), size: targets.filter { !items[$0].requestStarted }.count)
        let order = (items.compactMap { $0.confirmation?.order }.max() ?? 0) + 1
        let confirmation = UploadConfirmation(id: batch.id, order: order)
        let requestedPermissions = permissions == UploadPermissions() ? nil : permissions
        let childIDs = childIDs.sorted()
        beginBatchIfNeeded()
        var skipped: [UUID] = []
        for index in targets {
            items[index].inUploadBatch = true
            items[index].confirmation = confirmation
            if !items[index].requestStarted {
                items[index].notificationBatch = batch
                items[index].childIDs = childIDs
                items[index].batchName = batchName
                items[index].archiveDate = archiveDate
                items[index].permissions = requestedPermissions
            }
            items[index].confirmed = true
            if items[index].phase == .ready, !includePreparing || items[index].warning.isEmpty,
               let duplicateID = enqueuePreparedUpload(at: index) {
                skipped.append(duplicateID)
            }
        }
        let submittedDraftIDs = fromBatchDraft ? Set(targets.map { items[$0].id }) : []
        startConfirmedUploads(skipping: skipped, submittedDraftIDs: submittedDraftIDs)
    }

    func approvePreparedUpload(_ id: UUID) {
        guard let session, session.canEdit, let index = items.firstIndex(where: {
            $0.id == id && $0.ownerID == session.account?.id && $0.site == session.site.url.absoluteString && $0.awaitsOriginalApproval
        }) else { return }
        beginBatchIfNeeded()
        items[index].inUploadBatch = true
        let skipped = enqueuePreparedUpload(at: index).map { [$0] } ?? []
        startConfirmedUploads(skipping: skipped)
    }

    private func enqueuePreparedUpload(at index: Int) -> UUID? {
        let item = items[index]
        if !item.requestStarted,
           let original = items.first(where: {
               $0.id != item.id && $0.confirmed && !$0.isTerminal && !$0.awaitsOriginalApproval &&
                   $0.permissions == item.permissions && $0.sameOriginals(as: item)
           }) {
            items[index].skipDuplicate(of: original.id)
            return item.id
        }
        if !item.requestStarted, item.archiveDate == nil { items[index].archiveDate = item.albumArchiveDay() }
        items[index].phase = .queued
        items[index].message = ""
        return nil
    }

    private func startConfirmedUploads(skipping skipped: [UUID], submittedDraftIDs: Set<UUID> = []) {
        do {
            try persist()
            if !submittedDraftIDs.isEmpty, let preferences {
                preferences.submittedDraftIDs = preferences.submittedDraftIDs.intersection(uploadGroup).union(submittedDraftIDs)
            }
            if !skipped.isEmpty { resetCompletedBatchDraft() }
            for id in skipped { try? store?.removeFiles(id) }
            suspended = false
            start()
        } catch { }
    }
    func resume(_ id: UUID) {
        resume(phases: [.paused, .failed], ids: [id])
    }

    func pendingReplacementTarget(for item: UploadItem) -> Int? {
        guard item.phase == .failed, item.confirmed, item.mediaID == nil,
              case .pendingServerTask = item.duplicateSource else { return nil }
        if let mediaID = item.pendingUploadMediaID { return mediaID }
        // A conflict saved before the server sent the target may still match a cancelled local task.
        let matching = items.compactMap { old in
            old.phase == .cancelled && old.sameOriginals(as: item) ? old.mediaID : nil
        }
        return matching.count == 1 ? matching.first : nil
    }

    func replacePendingUpload(_ id: UUID, mediaID: Int) {
        guard let session, session.canEdit,
              let index = items.firstIndex(where: { $0.id == id && $0.site == site?.url.absoluteString &&
                  $0.ownerID == session.account?.id }),
              pendingReplacementTarget(for: items[index]) == mediaID else { return }
        items[index].replacePendingMediaID = mediaID
        resume(id)
    }

    func retryInterrupted(ids: Set<UUID>? = nil) {
        resume(phases: [.paused, .failed], ids: ids)
    }

    func resumePausedUploads() {
        resume(phases: [.paused], ids: pausedConfirmedUploadIDs)
    }

    private func resume(phases: Set<UploadPhase>, ids: Set<UUID>? = nil) {
        guard let site, let session, session.canEdit, let ownerID = session.account?.id else { return }
        let matches = items.indices.filter { index in
            let item = items[index]
            return item.site == site.url.absoluteString && item.ownerID == ownerID &&
                phases.contains(item.phase) && (ids?.contains(item.id) ?? true)
        }
        guard !matches.isEmpty else { return }
        let uploads = matches.filter { items[$0].confirmed }.map { items[$0].id }
        if !uploads.isEmpty, uploadGroup.isDisjoint(with: uploads) { beginBatchIfNeeded() }
        for i in matches {
            if items[i].confirmed { items[i].inUploadBatch = true }
            if workers[items[i].id] != nil {
                pendingResumes.insert(items[i].id)
                continue
            }
            requeue(at: i)
        }
        do {
            try persist()
            suspended = false
            start()
        } catch { }
    }

    private func requeue(at index: Int) {
        let item = items[index]
        items[index].phase = item.resources.isEmpty ? .selected : item.confirmed ? .queued : .ready
        items[index].message = ""
        items[index].retry = nil
        items[index].duplicateSource = nil
        items[index].pendingUploadMediaID = nil
        items[index].duplicateRecordCleared = nil
    }
    private func beginBatchIfNeeded() {
        let batch = uploadGroup
        if !items.contains(where: { batch.contains($0.id) && !$0.isTerminal && $0.phase != .failed }) {
            for index in items.indices where batch.contains(items[index].id) { items[index].inUploadBatch = nil }
            uploadTiming = UploadTiming()
        }
    }
    func pause(_ id: UUID) {
        pendingResumes.remove(id)
        guard let i = items.firstIndex(where: { $0.id == id }), !items[i].isTerminal else { return }
        items[i].phase = .paused
        if items[i].retry != nil { items[i].message = "" }
        items[i].retry = nil
        workers[id]?.task.cancel()
        do { try persist() } catch { }
        start()
    }

    func pauseUploads() {
        let ids = activeConfirmedUploadIDs
        guard !ids.isEmpty else { return }
        pendingResumes.subtract(ids)
        for i in items.indices where ids.contains(items[i].id) {
            items[i].phase = .paused
            items[i].message = ""
            items[i].retry = nil
        }
        for id in ids { workers[id]?.task.cancel() }
        inFlightBytes.removeAll()
        uploadTiming = UploadTiming()
        do { try persist() } catch { }
        start()
    }

    func pauseAll() {
        deferredForBackgroundExecution = false
        pendingResumes.removeAll()
        suspended = true
        workers.values.forEach { $0.task.cancel() }
        inFlightBytes.removeAll()
        uploadTiming = UploadTiming()
        preparations.removeAll()
        updatePreparationSpaceWait([])
        for i in items.indices where items[i].phase.canPause {
            items[i].phase = .paused
            items[i].retry = nil
        }
        updateRetryWake(at: nil)
        updateBackgroundWake()
        if store != nil { do { try persist() } catch { } }
        backgroundExecution?.end()
    }

    func restoreSelection(_ ids: Set<UUID>) {
        guard let session, session.canEdit else { return }
        let targets = Set(items(for: session).filter { ids.contains($0.id) &&
            ($0.canRestoreSelection || ($0.confirmed && !$0.isTerminal)) }.map(\.id))
        guard !targets.isEmpty else { return }
        for index in items.indices where targets.contains(items[index].id) {
            let item = items[index]
            pendingResumes.remove(item.id)
            items[index].confirmed = false
            if !item.requestStarted { items[index].notificationBatch = nil }
            items[index].inUploadBatch = nil
            items[index].confirmation = nil
            items[index].retainsCancelledSelection = nil
            if item.phase.needsPreparation { continue }
            workers[item.id]?.task.cancel()
            requeue(at: index)
        }
        do {
            try persist()
            suspended = false
            start()
        } catch { }
    }

    func cancelSelection(_ id: UUID) {
        guard let session, session.canEdit,
              items(for: session).contains(where: { $0.id == id && !$0.confirmed && !$0.isTerminal }),
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        pendingResumes.remove(id)
        workers[id]?.task.cancel()
        items[index].phase = .cancelled
        items[index].retainsCancelledSelection = true
        items[index].message = "可恢复为待上传。"
        do { try persist() } catch { }
        start()
    }

    func cancel(_ id: UUID) {
        pendingResumes.remove(id)
        guard let i = items.firstIndex(where: { $0.id == id }), !items[i].isTerminal || items[i].canRestoreSelection else { return }
        items[i].phase = .cancelled
        items[i].retry = nil
        items[i].retainsCancelledSelection = nil
        items[i].message = "已取消本机任务；未完成的服务端任务按现有 7 天策略清理。"
        let worker = workers[id]?.task
        worker?.cancel()
        do {
            try persist() // Persist intent before removing bytes, including when the app is killed.
            if worker == nil { try store?.removeFiles(id) }
        } catch { self.error = error.localizedDescription }
        start()
    }

    func prepareForBackground() {
        guard backgroundExecution != nil, !preparingForBackground else { return }
        preparingForBackground = true
        // Execution time lets us sign and checkpoint parts. The system session owns
        // their network transfers once the scene deactivates, even if time is granted later.
        activeServices.values.forEach { $0.setBackground(true) }
    }

    func enteredBackground() {
        guard backgroundExecution != nil, !inBackground else { return }
        prepareForBackground()
        inBackground = true
        updatePreparationSpaceWait(preparationsWaitingForSpace)
        updateBackgroundWake()
        trackBackgroundBatch()
        reportBackgroundProgress(immediate: true)
        beginBackgroundExecution()
    }
    func enteredForeground() {
        inBackground = false
        preparingForBackground = false
        activeServices.values.forEach { $0.setBackground(false) }
        backgroundExecution?.end()
        resumeDeferredWork()
    }

    func resumeDeferredWork() {
        if deferredForBackgroundExecution {
            deferredForBackgroundExecution = false
            suspended = false
        }
        start()
    }

    private func trackBackgroundBatch() {
        guard inBackground, !suspended else { return }
        let active = activeConfirmedUploadIDs
        guard !active.isEmpty else { return }
        backgroundBatch.formUnion(uploadGroup)
        backgroundBatch.formUnion(active)
    }

    private func reportBackgroundProgress(immediate: Bool = false) {
        guard inBackground, !suspended, !backgroundBatch.isEmpty else { return }
        let now = ContinuousClock.now
        if !immediate, let next = lastBackgroundProgress?.sentAt.advanced(by: .seconds(4)), now < next {
            if pendingBackgroundProgress == nil {
                pendingBackgroundProgress = Task { [weak self] in
                    try? await Task.sleep(until: next, clock: .continuous)
                    guard !Task.isCancelled, let self else { return }
                    self.pendingBackgroundProgress = nil
                    self.reportBackgroundProgress(immediate: true)
                }
            }
            return
        }
        pendingBackgroundProgress?.cancel()
        pendingBackgroundProgress = nil
        let progress = batchProgress(for: backgroundBatch)
        guard progress.total > 0 else { return }
        let update = BackgroundUpdate.progress(progress, estimate: uploadEstimate(for: backgroundBatch, at: now))
        guard update != lastBackgroundProgress?.update else { return }
        lastBackgroundProgress = (update, now)
        reportBackgroundUpdate(update)
    }

    private func resetBackgroundProgress() {
        pendingBackgroundProgress?.cancel()
        pendingBackgroundProgress = nil
        lastBackgroundProgress = nil
    }

    private func reportBackgroundResult() {
        guard !backgroundBatch.isEmpty, backgroundBatch.isDisjoint(with: activeConfirmedUploadIDs) else { return }
        let observed = items.filter { backgroundBatch.contains($0.id) }
        backgroundBatch = []
        resetBackgroundProgress()
        guard inBackground else { return }
        let completed = observed.filter { $0.phase == .complete || $0.phase == .skipped }.count
        let interrupted = observed.filter { $0.phase == .paused || $0.phase == .failed || $0.awaitsOriginalApproval }.count
        if completed > 0 || interrupted > 0 { reportBackgroundUpdate(.finished(completed: completed, interrupted: interrupted)) }
    }

    private func beginBackgroundExecution() {
        guard inBackground, running, !suspended, !hasBackgroundRetryExecution else { return }
        backgroundExecution?.begin { [weak self] in
            guard let self, self.inBackground, !self.suspended, !self.hasBackgroundRetryExecution,
                  self.backgroundTransport?.hasPendingTransfers != true else { return }
            self.deferWork()
        }
    }

    private func deferWork() {
        // The OS can suspend or terminate us immediately. Queue intent must survive
        // on disk, even if the cancelled worker never gets to run its catch block.
        deferredForBackgroundExecution = true
        suspended = true
        for (id, worker) in workers {
            guard let i = items.firstIndex(where: { $0.id == id }) else { continue }
            let resumeRequested = pendingResumes.remove(id) != nil
            if [.preparing, .uploading].contains(items[i].phase) || resumeRequested {
                items[i].phase = worker.work.waitingPhase
                items[i].message = "进度已保存，等待自动继续。"
            }
        }
        workers.values.forEach { $0.task.cancel() }
        inFlightBytes.removeAll()
        uploadTiming = UploadTiming()
        preparations.removeAll()
        do { try persist() } catch { deferredForBackgroundExecution = false; return }
        updateBackgroundWake()
        let count = backgroundBatch.intersection(activeConfirmedUploadIDs).count
        if count > 0 {
            resetBackgroundProgress()
            reportBackgroundUpdate(.waiting(remaining: count, progress: batchProgress(for: backgroundBatch)))
        }
    }
    // The server closes a full batch on final verification. For skipped or cancelled
    // items, keep the batch on disk until the server acknowledges the smaller total.
    private func finishSettledBatches() {
        guard let session, session.canEdit, let owner = session.account?.id,
              owner == configuredOwnerID, let scope = session.cacheScope else { return }
        let address = session.site.url.absoluteString
        var groups: [UploadNotificationBatch: [Int]] = [:]
        for i in items.indices {
            guard let batch = items[i].notificationBatch, items[i].ownerID == owner,
                  items[i].site == address, !closingBatches.contains(batch.id) else { continue }
            groups[batch, default: []].append(i)
        }
        var acknowledged = false
        for (batch, indices) in groups {
            guard indices.allSatisfy({ items[$0].isTerminal && workers[items[$0].id] == nil }) else { continue }
            let completed = indices.filter { items[$0].phase == .complete }.count
            if completed == 0 || completed == batch.size {
                for i in indices { items[i].notificationBatch = nil }
                acknowledged = true
                continue
            }
            closingBatches.insert(batch.id)
            Task { [weak self, weak session] in
                defer {
                    self?.closingBatches.remove(batch.id)
                    if let self, !self.running { self.backgroundExecution?.end() }
                }
                for attempt in 0..<4 {
                    guard let self, let session, self.session === session, session.cacheScope == scope, session.canEdit else { return }
                    do {
                        let response: [String: Bool] = try await session.post(
                            "/family/upload-batches/\(batch.id.uuidString.lowercased())/finish",
                            json: ["completed": completed], invalidatesLists: false)
                        guard response["ok"] == true else { return }
                        for i in self.items.indices where self.items[i].notificationBatch == batch {
                            self.items[i].notificationBatch = nil
                        }
                        try? self.persist()
                        return
                    } catch {
                        guard attempt < 3 else { return } // Retry the persisted group on the next wake-up.
                        do { try await Task.sleep(for: .seconds(2 << attempt)) } catch { return }
                    }
                }
            }
        }
        if acknowledged { try? persist() }
    }

    private func start() {
        finishSettledBatches()
        defer {
            reportBackgroundResult()
            reportBackgroundProgress()
            updateBackgroundWake()
        }
        guard !suspended, let session, session.canEdit, let ownerID = session.account?.id,
              ownerID == configuredOwnerID, let store else {
            updatePreparationSpaceWait([])
            return
        }
        let address = session.site.url.absoluteString
        let now = Date()
        let candidates = items.indices.filter { index in
            let item = items[index]
            return item.site == address && item.ownerID == ownerID && workers[item.id] == nil &&
                (item.phase == .queued || item.phase.isPendingPreparation)
        }
        let checkingSpace = !preparationsWaitingForSpace.isEmpty || candidates.contains { index in
            items[index].phase.isPendingPreparation && items[index].minimumPreparationBytes != nil
        }
        var availableSpace = checkingSpace ? try? store.availableOriginalBytes() : nil
        var waitingForSpace: Set<UUID> = []
        // Let another file start while the server verifies a fully transmitted file.
        // Keep one extra slot so slow confirmations do not build an unbounded backlog.
        let verifying = workers.values.contains(where: \.verifyingFinalResource)
        let uploadLimit = backgroundExecution == nil ? 1 : verifying ? 4 : 3
        var availableUploads = uploadLimit - uploadWorkerCount
        var canPrepareLocally = !workers.values.contains { $0.work == .localPreparation }
        // A slow cloud original leaves room for another cloud original and for local reads.
        var availableICloudPreparations = 2 - workers.values.filter { $0.work == .iCloudPreparation }.count
        // Fill free slots with confirmed work first, keeping the order within each group.
        let schedule = candidates.filter { items[$0].confirmed } + candidates.filter { !items[$0].confirmed }
        for index in schedule {
            if !checkingSpace && availableUploads <= 0 && !canPrepareLocally && availableICloudPreparations == 0 { break }
            let item = items[index]
            let required = max(1, item.minimumPreparationBytes ?? 0, item.sourceByteCount ?? 0)
            if item.phase.isPendingPreparation, let availableSpace, required < UploadStore.cacheLimit, required > availableSpace {
                waitingForSpace.insert(item.id)
                continue
            }
            let work: Work
            switch item.phase {
            case .queued where availableUploads > 0 && (item.retry?.notBefore ?? now) <= now:
                work = .upload
                availableUploads -= 1
            case .selected where canPrepareLocally:
                work = .localPreparation
                canPrepareLocally = false
            case .waitingForICloud where availableICloudPreparations > 0:
                work = .iCloudPreparation
                availableICloudPreparations -= 1
            default: continue
            }
            if work != .upload, let remaining = availableSpace, required < UploadStore.cacheLimit {
                availableSpace = remaining - required
            }
            workers[item.id] = Worker(work: work, task: Task {
                await run(work, at: index, session: session, store: store)
            })
        }
        updatePreparationSpaceWait(waitingForSpace)
        let nextRetry = items.lazy.filter {
            $0.phase == .queued && $0.site == address && $0.ownerID == ownerID && self.workers[$0.id] == nil
        }.compactMap { $0.retry?.notBefore }.filter { $0 > now }.min()
        updateRetryWake(at: nextRetry)
        trackBackgroundBatch()
        beginBackgroundExecution()
    }

    private func updatePreparationSpaceWait(_ waiting: Set<UUID>) {
        if preparationsWaitingForSpace != waiting { preparationsWaitingForSpace = waiting }
        if waiting.isEmpty || inBackground {
            preparationSpaceWake?.cancel()
            preparationSpaceWake = nil
        } else if preparationSpaceWake == nil {
            preparationSpaceWake = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                self.preparationSpaceWake = nil
                self.start()
            }
        }
    }

    private func updateRetryWake(at date: Date?) {
        guard retryWakeDate != date else { return }
        retryWake?.cancel()
        retryWakeDate = date
        retryWake = date.map { scheduled in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, scheduled.timeIntervalSinceNow)))
                guard let self, !Task.isCancelled else { return }
                self.start()
            }
        }
    }

    private func updateBackgroundWake() {
        let now = Date()
        let shouldRecover = inBackground && !hasBackgroundRetryExecution && (!suspended || deferredForBackgroundExecution)
            && items.contains { item in
                item.confirmed && item.ownerID == configuredOwnerID && item.site == site?.url.absoluteString
                    && ((item.phase.needsPreparation && !preparationsWaitingForSpace.contains(item.id)) || item.phase == .uploading ||
                        (item.phase == .queued && (item.retry?.notBefore ?? now) <= now))
            }
        // A lease can expire before any request is handed off. In that case there is
        // no session completion to wake us and start the next queued file.
        backgroundRecoveryDate = shouldRecover ? (backgroundRecoveryDate ?? now.addingTimeInterval(15)) : nil
        scheduleBackgroundWake?([retryWakeDate, backgroundRecoveryDate].compactMap { $0 }.min())
    }

    private func run(_ work: Work, at index: Int, session: NativeSession, store: UploadStore) async {
        let id = items[index].id
        defer {
            workers[id] = nil
            if items[index].phase == .cancelled && !items[index].canRestoreSelection { try? store.removeFiles(id) }
            if pendingResumes.remove(id) != nil && [.paused, .failed].contains(items[index].phase) {
                requeue(at: index)
                do { try persist() } catch { }
            }
            switch work {
            case .localPreparation, .iCloudPreparation: preparations[id] = nil
            case .upload:
                activeServices[id] = nil
                inFlightBytes[id] = nil
                setUploadActivity(nil, for: id)
            }
            start()
            if work == .upload, uploadWorkerCount == 0, activeConfirmedUploadIDs.isEmpty { uploadTiming = UploadTiming() }
            if !running { backgroundExecution?.end() }
        }
        guard !Task.isCancelled, !suspended, session.canEdit, session.account?.id == items[index].ownerID,
              items[index].phase == work.waitingPhase else { return }
        do {
            switch work {
            case .localPreparation, .iCloudPreparation:
                try await prepareItem(at: index, store: store, allowICloud: work == .iCloudPreparation)
            case .upload: try await uploadItem(at: index, session: session, store: store)
            }
        } catch {
            guard items[index].phase != .cancelled else { return }
            if Task.isCancelled || error is CancellationError || items[index].phase == .paused {
                if !Task.isCancelled || (items[index].phase != work.waitingPhase && items[index].phase != .ready) {
                    items[index].phase = .paused
                    items[index].message = work == .upload
                        ? "已安全暂停；继续时读取服务端分片状态。"
                        : "已暂停读取原件，继续后重新准备。"
                }
            } else if work == .localPreparation, error is PhotoOriginals.ICloudRequired {
                items[index].phase = .waitingForICloud
                items[index].message = ""
            } else if work != .upload, let space = error as? OriginalSpaceRequired {
                let required = max(space.bytes, items[index].sourceByteCount ?? 0)
                if required >= UploadStore.cacheLimit {
                    items[index].phase = .failed
                    items[index].message = "这一项原件达到 8 GiB 缓存上限，无法准备。"
                } else {
                    items[index].phase = work.waitingPhase
                    items[index].minimumPreparationBytes = required
                    items[index].message = ""
                }
            } else if work == .upload, backgroundExecution != nil, UploadRetry.isTransient(error) {
                let attempt = (items[index].retry?.attempt ?? 0) + 1
                items[index].retry = UploadRetry(attempt: attempt, notBefore: Date().addingTimeInterval(retryDelay(attempt)))
                items[index].phase = .queued
                if let server = error as? UploadHTTPError, server.status == 503, server.retryAfter != nil {
                    items[index].message = server.localizedDescription
                } else {
                    items[index].message = "网络或服务器暂时不可用，将自动重试并核对已传分片。"
                }
            } else {
                items[index].phase = .failed
                items[index].retry = nil
                // Avoid exposing signed URLs carried by network errors.
                if error is URLError {
                    items[index].message = work == .upload
                        ? "网络中断，原件与已完成分片已保留，请重试。"
                        : "读取原件时网络中断，请重试。"
                } else {
                    items[index].message = error.localizedDescription
                }
            }
            if let http = error as? UploadHTTPError, !http.isCloudPart {
                if http.status == 409 && items[index].phase == .failed {
                    switch http.detail {
                    case "相同原件已有未完成上传，请继续原任务，不能重复创建":
                        items[index].duplicateSource = .pendingServerTask
                        items[index].pendingUploadMediaID = http.pendingUploadMediaID
                        if http.pendingUploadMediaID != nil {
                            items[index].message = "已有相同文件的未完成上传，可覆盖旧任务后重新上传。"
                        }
                    case "相同原件已有记录，无法重复创建":
                        items[index].duplicateSource = .unavailable
                    default: break
                    }
                } else if [401, 403].contains(http.status) {
                    self.error = http.localizedDescription
                    pauseAll()
                }
            }
            do { try persist() } catch { return }
        }
    }

    private func prepareItem(at index: Int, store: UploadStore, allowICloud: Bool) async throws {
        let started = Date()
        let id = items[index].id
        items[index].phase = .preparing
        try persist()
        preparations[id] = Preparation(bytesRead: 0, iCloudFraction: nil, bytesPerSecond: 0,
                                       sampledAt: started, startedAt: started)
        let source = items[index]
        let extraction = Task.detached(priority: .utility) { [weak self, prepareOriginals] in
            try await prepareOriginals(source, store, allowICloud) { [weak self] bytes, total, message, iCloudFraction in
                let sampledAt = Date()
                Task { @MainActor in
                    guard let self, let previous = self.preparations[id], previous.startedAt == started,
                          self.items[index].phase == .preparing, sampledAt >= previous.sampledAt else { return }
                    if self.items[index].sourceByteCount != total { self.items[index].sourceByteCount = total }
                    if self.items[index].message != message { self.items[index].message = message }
                    let elapsed = max(0.25, sampledAt.timeIntervalSince(started))
                    self.preparations[id] = Preparation(bytesRead: bytes, iCloudFraction: iCloudFraction,
                                                        bytesPerSecond: Double(bytes) / elapsed, sampledAt: sampledAt, startedAt: started)
                }
            }
        }
        var prepared = try await withTaskCancellationHandler { try await extraction.value } onCancel: { extraction.cancel() }
        try Task.checkCancellation()
        // The user can confirm or return this item while PhotoKit is preparing its bytes.
        let current = items[index]
        prepared.confirmed = current.confirmed
        prepared.inUploadBatch = current.inUploadBatch
        prepared.childIDs = current.childIDs
        prepared.batchName = current.batchName
        prepared.notificationBatch = current.notificationBatch
        prepared.confirmation = current.confirmation
        prepared.archiveDate = current.archiveDate
        prepared.permissions = current.permissions
        prepared.minimumPreparationBytes = nil
        items[index] = prepared
        let skipped = prepared.confirmed && prepared.warning.isEmpty ? enqueuePreparedUpload(at: index) : nil
        try persist()
        if let skipped {
            resetCompletedBatchDraft()
            try? store.removeFiles(skipped)
        }
    }

    private func uploadItem(at index: Int, session: NativeSession, store: UploadStore) async throws {
        let id = items[index].id
        items[index].inUploadBatch = true
        uploadTiming.begin()
        if recoveredTransferCleanup == nil, let backgroundTransport, !inBackground {
            // All files must wait for the same cleanup before reconciling COS state.
            recoveredTransferCleanup = Task { await backgroundTransport.cancelRecoveredTransfers() }
        }
        await recoveredTransferCleanup?.value
        try Task.checkCancellation()
        let service = serviceFactory(session, items[index].ownerID, backgroundTransport)
        activeServices[id] = service
        service.setBackground(preparingForBackground)
        service.onBackgroundWake = { [weak self] in self?.beginBackgroundExecution() }
        let reportProgress: @MainActor (Int64, Int64) -> Void = { [weak self] inFlight, sent in
            guard let self, self.activeServices[id] === service, self.items[index].phase == .uploading else { return }
            self.uploadTiming.record(sent)
            self.inFlightBytes[id] = inFlight
            self.reportBackgroundProgress()
        }
        let reportActivity: @MainActor (Set<UploadActivity>) -> Void = { stages in
            self.setUploadActivity(stages, for: id)
        }
        items[index].phase = .uploading
        reportActivity([.checkingOriginal])
        items[index].message = ""
        try persist()
        // Rehash disk bytes before every resume; a corrupted cache must never masquerade as an original.
        for resource in items[index].resources where !resource.complete {
            let url = try store.file(resource, itemID: id)
            let hashing = Task.detached(priority: .utility) {
                try FileIntegrity.fingerprint(url, check: { try Task.checkCancellation() })
            }
            let hash = try await withTaskCancellationHandler { try await hashing.value } onCancel: { hashing.cancel() }
            guard hash.sha256 == resource.sha256 && hash.crc64 == resource.crc64 && hash.size == resource.size else {
                throw UploadFailure(message: "本机原件校验不符。请删除任务缓存后重新从相册选择。")
            }
        }
        try Task.checkCancellation()
        if items[index].mediaID == nil {
            // Pending items from earlier releases can use this default before their first request.
            // An idempotent retry must send exactly the payload already persisted.
            if !items[index].requestStarted && items[index].archiveDate == nil {
                items[index].archiveDate = items[index].albumArchiveDay()
            }
            items[index].requestStarted = true
            let body = try items[index].body()
            try persist() // The UUID and exact payload must survive a lost create response.
            let withPermissions = items[index].permissions != nil
            let creation = try await MultipartUploader.retry(onRetry: { reportActivity([.retrying]) }) {
                reportActivity([.creatingUpload])
                return try await service.create(body: body, key: id, withPermissions: withPermissions)
            }
            if creation.duplicate != true {
                guard creation.tasks.count == items[index].resources.count else { throw UploadFailure(message: "服务端返回的资源任务不完整。") }
                for r in items[index].resources.indices {
                    let resource = items[index].resources[r]
                    guard let task = creation.tasks.first(where: { $0.file_role == resource.role }), task.sha256 == resource.sha256, task.file_size == resource.size else { throw UploadFailure(message: "服务端资源任务不匹配。") }
                    items[index].resources[r].task = task
                }
            }
            items[index].mediaID = creation.media_id
            items[index].duplicate = creation.duplicate == true
            try persist()
        }
        if !items[index].duplicate {
            let concurrentParts = items[index].mediaType == "video" ? 1 : 2
            let lastPendingResource = items[index].resources.lastIndex { !$0.complete }
            for r in items[index].resources.indices {
                try Task.checkCancellation()
                let resource = items[index].resources[r]
                if resource.complete { continue }
                try await MultipartUploader.upload(resource, file: store.file(resource, itemID: id), service: service,
                                                   concurrentParts: concurrentParts, progress: reportProgress, activity: { stages in
                    reportActivity(stages)
                    if r == lastPendingResource, stages.contains(.verifyingFile), self.workers[id]?.verifyingFinalResource == false {
                        self.workers[id]?.verifyingFinalResource = true
                        self.start()
                    }
                }) { bytes, complete in
                    if complete, let startedAt = self.workers[id]?.verificationStartedAt {
                        self.uploadTiming.recordVerification(since: startedAt)
                        self.workers[id]?.verificationStartedAt = nil
                    }
                    self.items[index].resources[r].uploadedBytes = bytes
                    self.items[index].resources[r].complete = complete
                    self.inFlightBytes[id] = nil
                    try self.persist()
                    self.reportBackgroundProgress()
                }
            }
            guard items[index].resources.allSatisfy(\.complete) else { throw UploadFailure(message: "仍有未通过完整性校验的资源。") }
        }
        session.uploadCompleted()
        // A successful server completion cannot be undone by cancelling the local UI.
        if items[index].phase != .cancelled || items[index].canRestoreSelection {
            items[index].retainsCancelledSelection = nil
            items[index].retry = nil
            items[index].phase = items[index].duplicate ? .skipped : .complete
            if items[index].duplicate {
                items[index].message = "相同原件已上传，本次已跳过。"
            } else if items[index].permissions?.adminsOnly == true {
                items[index].message = "全部资源已通过服务端校验，仅管理员可在时间线查看。"
            } else {
                items[index].message = "全部资源已通过服务端校验，可返回时间线查看。"
            }
        }
        try persist()
        resetCompletedBatchDraft()
        try? store.removeFiles(id)
    }
}
