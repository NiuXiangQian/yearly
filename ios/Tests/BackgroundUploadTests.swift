import Foundation
import Photos

// Every request, including the file-backed PUT, is intercepted. No production media,
// credentials or COS are used. Held requests let tests expire a lease mid-transfer.
private final class BackgroundHTTP: URLProtocol {
    static let lock = NSLock()
    static var hold: String?
    static var held: [BackgroundHTTP] = []
    static var requests: [URLRequest] = []
    static var tasks: [String: [String: Any]] = [:]
    static var parts: [String: [Int]] = [:]
    static var completed: Set<String> = []
    static var rejectPUT = false
    static var putError: URLError.Code?
    static var putErrorPath: String?
    static var duplicateMediaID: Int?
    static var receiptIDs: [String: Int] = [:]
    private let state = NSLock()
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let waiting: Bool
        if Self.hold == "later part signatures", request.url!.path.hasSuffix("/sign") {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            waiting = query?.first(where: { $0.name == "number" })?.value != "1"
        } else if Self.hold == "first part reconciliation" {
            waiting = Self.held.isEmpty && request.httpMethod == "GET" &&
                request.url!.pathComponents.count == 5 && request.url!.path.hasPrefix("/yearly/api/uploads/")
        } else {
            waiting = request.url!.absoluteString.contains(Self.hold ?? "never-match")
        }
        if waiting { Self.held.append(self) }
        Self.lock.unlock()
        if !waiting { respond() }
    }
    override func stopLoading() { state.lock(); stopped = true; state.unlock() }
    private func respond() {
        state.lock(); defer { state.unlock() }
        guard !stopped else { return }
        stopped = true
        Self.lock.lock()
        var body: [String: Any] = [:], status = 200
        let path = request.url!.path
        if request.httpMethod == "PUT", let code = Self.putError,
           Self.putErrorPath.map(path.hasSuffix) ?? true {
            Self.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        if path.hasSuffix("/auth/me") {
            body = ["id": 1, "role": "member", "csrf_token": "synthetic-csrf"]
        } else if path.hasPrefix("/yearly/api/family/upload-batches/"), path.hasSuffix("/finish") {
            precondition(request.httpMethod == "POST")
            body = ["ok": true]
        } else if path == "/yearly/api/uploads", let mediaID = Self.duplicateMediaID {
            body = ["media_id": mediaID, "duplicate": true, "tasks": []]
        } else if path == "/yearly/api/uploads" || path == "/yearly/api/uploads/with-permissions" {
            var payload = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    payload.append(contentsOf: buffer.prefix(count))
                }
            }
            let input = try! JSONSerialization.jsonObject(with: payload) as! [String: Any]
            if path.hasSuffix("/with-permissions") {
                precondition(input["link_share_allowed"] as? Bool == false && input["share_allowed"] as? Bool == false)
            }
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")!
            let mediaID = Self.receiptIDs[key] ?? 42
            let files = input["files"] as! [[String: Any]]
            let tasks = files.map { file -> [String: Any] in
                let id = key + "-" + (file["file_role"] as! String)
                let task: [String: Any] = ["id": id, "media_id": mediaID, "sha256": file["sha256"]!,
                    "file_size": file["file_size"]!, "file_role": file["file_role"]!, "part_size": 4, "status": "pending"]
                Self.tasks[id] = task
                return task
            }
            body = ["media_id": mediaID, "duplicate": false, "tasks": tasks]
        } else if request.httpMethod == "PUT" {
            let id = request.url!.deletingLastPathComponent().lastPathComponent, number = Int(request.url!.lastPathComponent)!
            if Self.rejectPUT { status = 400 }
            else { Self.parts[id, default: []].append(number) }
        } else if path.hasSuffix("/sign") {
            let number = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!
            let id = request.url!.pathComponents[4]
            body = ["url": "https://cos.invalid/parts/\(id)/\(number)", "headers": [:]]
        } else if path.hasSuffix("/complete") {
            let id = request.url!.pathComponents[4]
            let size = Self.tasks[id]!["file_size"] as! Int
            precondition(Set(Self.parts[id] ?? []).count == (size + 3) / 4)
            Self.completed.insert(id)
            body = ["status": "complete"]
        } else {
            let id = request.url!.lastPathComponent, size = Self.tasks[id]!["file_size"] as! Int
            body = ["status": Self.completed.contains(id) ? "complete" : "uploading",
                    "parts": Set(Self.parts[id] ?? []).sorted().map { ["number": $0, "size": min(4, size - ($0 - 1) * 4)] }]
        }
        Self.lock.unlock()
        let data = try! JSONSerialization.data(withJSONObject: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    static func acknowledgeFirstPart(of id: UUID) {
        let suffix = "/\(id.uuidString.lowercased())-original/1"
        let part = lock.withLock { held.remove(at: held.firstIndex { $0.request.url!.path.hasSuffix(suffix) }!) }
        part.respond()
    }
    static func release() {
        lock.lock(); hold = nil; let values = held; held = []; lock.unlock()
        values.forEach { $0.respond() }
    }
    static func reset(hold: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        self.hold = hold; held = []; requests = []; tasks = [:]; parts = [:]; completed = []; rejectPUT = false; putError = nil
        duplicateMediaID = nil; receiptIDs = [:]; putErrorPath = nil
    }
    static func waiting() -> Bool { lock.lock(); defer { lock.unlock() }; return !held.isEmpty }
    static func captured() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}

private struct SyntheticCredentials: SessionCredentialStore {
    func read(site: String) throws -> SessionCredential? { SessionCredential(value: "synthetic-session", expires: Date().addingTimeInterval(3600)) }
    func write(_ credential: SessionCredential?, site: String) throws { }
}
@MainActor private final class ExecutionLease: UploadBackgroundExecution {
    var expiration: (@MainActor () -> Void)?
    var begins = 0
    func begin(expiration: @escaping @MainActor () -> Void) { if self.expiration == nil { begins += 1; self.expiration = expiration } }
    func end() { expiration = nil }
    func expire() { let callback = expiration; end(); callback?() }
}

private actor PreparationGate {
    private var openIDs: Set<UUID> = []

    func open(_ id: UUID) { openIDs.insert(id) }

    func wait(for id: UUID) async throws {
        while !openIDs.contains(id) { try await Task.sleep(nanoseconds: 10_000_000) }
        try Task.checkCancellation()
    }
}

private func original(_ role: String, data: Data, item: UploadItem, store: UploadStore) throws -> UploadResource {
    let directory = store.itemDirectory(item.id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent(role)
    try data.write(to: file)
    let hash = try FileIntegrity.fingerprint(file)
    return UploadResource(role: role, filename: role, mimeType: "application/octet-stream",
                          path: role, size: hash.size, sha256: hash.sha256, crc64: hash.crc64)
}

@main struct BackgroundUploadTests {
    @MainActor static func wait(_ description: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Timed out: \(description)")
    }
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yearly-background-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BackgroundHTTP.self]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel() }
        let transport = BackgroundUploadTransport(configuration: config, directory: root.appendingPathComponent("parts"))
        defer { transport.invalidate() }
        let site = SiteOrigin("https://yearly.invalid/yearly/")!
        let session = NativeSession(site: site, store: SyntheticCredentials(), transport: http, cacheDirectory: root.appendingPathComponent("lists"))
        BackgroundHTTP.reset()
        await session.restore()
        precondition(session.canEdit)

        func service(_ session: NativeSession, _ owner: Int, _ background: BackgroundUploadTransport?) -> UploadAPI {
            UploadAPI(site: session.site, ownerID: owner, cookieProvider: { session.cookies() }, session: http, backgroundTransport: background)
        }

        func queue(_ name: String, live: Bool = false, count: Int = 1, execution: ExecutionLease? = nil,
                   extensionMode: Bool = false, phases: [UploadPhase] = [],
                   retryDelay: @escaping (Int) -> TimeInterval = UploadRetry.delay,
                   preparations: [UploadItem] = [],
                   prepareOriginals: @escaping UploadQueue.PrepareOriginals = { _, _, _, _ in
                       preconditionFailure("Unexpected Photos request")
                   },
                   updates: @escaping @MainActor (UploadQueue.BackgroundUpdate) -> Void = { _ in }) throws -> UploadQueue {
            let store = try UploadStore(directory: root.appendingPathComponent(name))
            var items: [UploadItem] = []
            for number in 0..<count {
                var item = UploadItem(assetIdentifier: "synthetic-\(number)", site: site.url.absoluteString, ownerID: 1, name: name, mediaType: live ? "live_photo" : "photo")
                for role in live ? ["original", "live_video"] : ["original"] {
                    item.resources.append(try original(role, data: Data("synthetic-\(role)-\(number)".utf8),
                                                       item: item, store: store))
                }
                item.confirmed = true
                item.phase = phases.isEmpty ? .paused : phases[number]
                items.append(item)
            }
            try store.save(preparations + items)
            let result = UploadQueue(store: store, backgroundExecution: extensionMode ? nil : (execution ?? ExecutionLease()),
                                     backgroundTransport: transport, reportBackgroundUpdate: updates,
                                     retryDelay: retryDelay, prepareOriginals: prepareOriginals, serviceFactory: service)
            result.configure(session: session)
            return result
        }

        let preferences = UploadPreferences(site: site, ownerID: 1)
        let previousDraft = preferences.batchNameDraft
        let previousProfiles = preferences.selectedProfiles
        let previousDraftIDs = preferences.submittedDraftIDs
        defer {
            preferences.batchNameDraft = previousDraft
            preferences.saveProfiles(previousProfiles)
            preferences.submittedDraftIDs = previousDraftIDs
        }
        preferences.batchNameDraft = nil
        preferences.saveProfiles([])
        preferences.submittedDraftIDs = []
        let confirmed = UploadItem(assetIdentifier: "one", site: site.url.absoluteString, ownerID: 1,
                                   name: "one.jpg", mediaType: "photo", phase: .paused, batchName: "冬游", confirmed: true)
        let awaitingConfirmation = UploadItem(assetIdentifier: "two", site: site.url.absoluteString, ownerID: 1,
                                              name: "two.jpg", mediaType: "photo", phase: .ready)
        let draftQueue = try queue("batch-name", count: 0, preparations: [confirmed, awaitingConfirmation])
        precondition(draftQueue.batchDraft.name == "冬游")
        draftQueue.updateBatchDraft(.init(name: "海边"))
        let draftStore = try UploadStore(directory: root.appendingPathComponent("batch-name"))
        func reopenDraft() -> UploadQueue {
            let queue = UploadQueue(store: draftStore)
            queue.configure(session: session)
            return queue
        }
        let reopenedDraft = reopenDraft()
        precondition(reopenedDraft.batchDraft.name == "海边" && reopenedDraft.items[0].batchName == "冬游")
        reopenedDraft.updateBatchDraft(.init())
        precondition(reopenDraft().batchDraft.name == "")

        BackgroundHTTP.reset()
        BackgroundHTTP.rejectPUT = true
        let resetStore = try UploadStore(directory: root.appendingPathComponent("reset-completed-draft"))
        let resetItems = try ["first", "duplicate", "next"].map { name in
            var item = UploadItem(assetIdentifier: name, site: site.url.absoluteString, ownerID: 1,
                                  name: "\(name).jpg", mediaType: "photo", phase: .ready)
            let data = Data((name == "duplicate" ? "first" : name).utf8)
            item.resources = [try original("original", data: data, item: item, store: resetStore)]
            return item
        }
        let resetQueue = try queue("reset-completed-draft", count: 0, preparations: resetItems)
        let customDraft = UploadQueue.BatchDraft(name: "家庭照片", profileIDs: [2, 5], useArchiveDate: true,
            archiveDate: Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 12))!,
            permissions: .init(linkSharingAllowed: false, adminsOnly: true), uploadWhilePreparing: true)
        resetQueue.updateBatchDraft(customDraft)
        let resetIDs = Set(resetItems.prefix(2).map(\.id))
        resetQueue.confirmDraft(ids: resetIDs, includePreparing: true)
        try await wait("one upload fails after the duplicate is skipped") { resetQueue.items[0].phase == .failed }
        precondition(resetQueue.items.map(\.phase) == [.failed, .skipped, .ready])
        precondition(resetQueue.batchDraft == customDraft && preferences.submittedDraftIDs == resetIDs)

        BackgroundHTTP.lock.withLock { BackgroundHTTP.rejectPUT = false }
        resetQueue.enteredBackground()
        resetQueue.resume(resetItems[0].id)
        try await wait("the completed retry resets the submitted draft in the background") { !resetQueue.running }
        precondition(resetQueue.items.map(\.phase) == [.complete, .skipped, .ready])
        let reset = resetQueue.batchDraft
        precondition(reset.name.isEmpty && reset.profileIDs.isEmpty && !reset.useArchiveDate &&
            reset.permissions == UploadPermissions() && !reset.uploadWhilePreparing)
        precondition(resetQueue.items[0].batchName == customDraft.name && resetQueue.items[0].childIDs == [2, 5] &&
            resetQueue.items[0].archiveDate == "2026-12-02" && resetQueue.items[0].permissions == customDraft.permissions)
        let reopenedReset = UploadQueue(store: resetStore)
        reopenedReset.configure(session: session)
        precondition(reopenedReset.batchDraft.name.isEmpty && reopenedReset.batchDraft.profileIDs.isEmpty && preferences.submittedDraftIDs.isEmpty)

        resetQueue.enteredForeground()
        BackgroundHTTP.lock.withLock { BackgroundHTTP.hold = "/complete" }
        resetQueue.updateBatchDraft(customDraft)
        resetQueue.confirmDraft(ids: [resetItems[2].id], includePreparing: false)
        try await wait("the next upload reaches verification") { BackgroundHTTP.waiting() }
        var editedDraft = customDraft
        editedDraft.name = "下一批"
        resetQueue.updateBatchDraft(editedDraft)
        BackgroundHTTP.release()
        try await wait("verification leaves the newly edited draft available") { !resetQueue.running }
        precondition(resetQueue.items[2].phase == .complete && resetQueue.items[2].batchName == customDraft.name)
        precondition(resetQueue.batchDraft == editedDraft && preferences.batchNameDraft == editedDraft.name)

        BackgroundHTTP.reset(hold: "/parts/")
        let lease = ExecutionLease()
        var updates: [UploadQueue.BackgroundUpdate] = []
        let first = try queue("live", live: true, count: 2, execution: lease, updates: { updates.append($0) })
        first.retryInterrupted()
        try await wait("both files have two PUTs outstanding") {
            BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 4
        }
        precondition(!transport.hasPendingTransfers, "foreground upload must start without waiting for the daemon")
        first.prepareForBackground()
        precondition(transport.hasPendingTransfers, "the daemon PUT must be submitted before entering the background")
        precondition(updates.isEmpty, "temporary deactivation must not post a notification")
        let firstSnapshot = first.batchProgress(for: first.uploadGroup)
        first.enteredBackground()
        try await wait("hand off the active foreground part to the daemon") { transport.hasPendingTransfers }
        let staged = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("parts"), includingPropertiesForKeys: nil)
        let stagedBodies = try staged.map { try Data(contentsOf: $0) }
        precondition(stagedBodies.count == 4 && Set(stagedBodies) == Set(["synt", "heti"].map { Data($0.utf8) }))
        first.enteredBackground()
        first.enteredBackground() // Duplicate lifecycle delivery must preserve the running work.
        precondition(first.items[0].phase == .uploading && lease.begins == 1)
        lease.expire()
        precondition(first.items[0].phase == .uploading, "expiration cannot cancel a daemon PUT")
        BackgroundHTTP.release()
        try await wait("both Live Photo resources complete in background") { !first.running }
        precondition(first.items.allSatisfy { $0.phase == .complete && $0.resources.allSatisfy(\.complete) })
        precondition(lease.begins >= 2 && lease.expiration == nil)
        precondition(updates.first == .progress(firstSnapshot) && updates.last == .finished(completed: 2, interrupted: 0),
                     "Background updates must show progress and finish with the confirmed batch result")
        let puts = BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }
        precondition(puts.count > 2)
        for put in puts {
            precondition(put.url?.host == "cos.invalid")
            for header in ["Cookie", "Origin", "X-CSRF-Token", "Authorization", "Idempotency-Key"] {
                precondition(put.value(forHTTPHeaderField: header) == nil)
            }
        }
        let remainingParts = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("parts").path)
        precondition(remainingParts.isEmpty)

        BackgroundHTTP.reset(hold: "-original/1")
        let parallel = try queue("three-files", count: 5, phases: Array(repeating: .queued, count: 5))
        let ids = parallel.items.map(\.id)
        try await wait("three files transfer parts while the fourth and fifth wait") {
            parallel.items.prefix(3).allSatisfy { $0.uploadedBytes == $0.size - 4 }
        }
        precondition(parallel.items.map(\.phase) == [.uploading, .uploading, .uploading, .queued, .queued])
        BackgroundHTTP.acknowledgeFirstPart(of: ids[1])
        try await wait("the fourth starts as soon as the middle file finishes") {
            parallel.items[1].phase == .complete && parallel.items[3].uploadedBytes == parallel.items[3].size - 4
        }
        precondition(parallel.items[0].phase == .uploading && parallel.items[2].phase == .uploading && parallel.items[4].phase == .queued)
        parallel.pause(ids[2])
        try await wait("pausing just the third file frees a slot for the fifth") {
            parallel.items[4].uploadedBytes == parallel.items[4].size - 4
        }
        precondition(parallel.items[2].phase == .paused && parallel.items[0].phase == .uploading && parallel.items[3].phase == .uploading)
        parallel.resume(ids[2])
        precondition(parallel.items[2].phase == .queued)
        BackgroundHTTP.release()
        try await wait("all five files including the resumed file complete") { !parallel.running }
        precondition(parallel.items.allSatisfy { $0.phase == .complete })
        precondition(parallel.items.allSatisfy { parallel.bytesSent($0) == $0.size })
        let parallelCreates = BackgroundHTTP.captured().compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        precondition(parallelCreates.count == 5 && Set(parallelCreates).count == 5)

        BackgroundHTTP.reset(hold: "/complete")
        let verifying = try queue("overlap-final-verification", count: 5, phases: Array(repeating: .queued, count: 5))
        try await wait("the fourth file transfers while the server is still verifying the first three") {
            verifying.items.prefix(4).allSatisfy {
                verifying.uploadStatus(for: $0) == UploadActivity.verifyingFile.rawValue && $0.uploadedBytes == $0.size
            }
        }
        precondition(verifying.items.prefix(4).allSatisfy { $0.phase == .uploading })
        precondition(verifying.items[4].phase == .queued, "verification can free only one extra worker slot")
        BackgroundHTTP.release()
        try await wait("all files complete after the server verifies them") { !verifying.running }
        precondition(verifying.items.allSatisfy { $0.phase == .complete })

        BackgroundHTTP.reset(hold: "first part reconciliation")
        let reconciling = try queue("overlap-part-reconciliation", count: 2, phases: [.queued, .queued])
        try await wait("another file completes while one file is still checking its existing parts") {
            reconciling.items.contains { $0.phase == .complete } &&
                reconciling.items.contains { reconciling.uploadStatus(for: $0) == UploadActivity.checkingParts.rawValue }
        }
        BackgroundHTTP.release()
        try await wait("the original file resumes after checking its existing parts") { !reconciling.running }
        precondition(reconciling.items.allSatisfy { $0.phase == .complete })

        BackgroundHTTP.reset(hold: "-original/1")
        let pipelined = try queue("delayed-first-confirmation", phases: [.queued])
        try await wait("later parts are confirmed while the first PUT awaits acknowledgement") {
            pipelined.items[0].uploadedBytes == pipelined.items[0].size - 4 && BackgroundHTTP.waiting()
        }
        precondition(!BackgroundHTTP.captured().contains { $0.url!.path.hasSuffix("/complete") })
        BackgroundHTTP.release()
        try await wait("all acknowledged parts complete once") { !pipelined.running }
        precondition(pipelined.items[0].phase == .complete)
        precondition(BackgroundHTTP.captured().filter { $0.url!.path.hasSuffix("/complete") }.count == 1)

        BackgroundHTTP.reset(hold: "/parts/")
        let foreground = try queue("return-to-foreground")
        foreground.retryInterrupted()
        foreground.enteredBackground()
        try await wait("daemon PUT pending") { transport.hasPendingTransfers && BackgroundHTTP.waiting() }
        let requestsBeforeReturn = BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count
        foreground.enteredForeground()
        try await wait("foreground takes over the delayed PUT") {
            !transport.hasPendingTransfers &&
                BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count > requestsBeforeReturn
        }
        BackgroundHTTP.release()
        try await wait("foreground upload completes") { !foreground.running }
        precondition(foreground.items[0].phase == .complete)

        BackgroundHTTP.reset(hold: "/parts/")
        let paused = try queue("manual-pause")
        paused.retryInterrupted()
        try await wait("transfer to pause") { BackgroundHTTP.waiting() }
        paused.enteredBackground()
        try await wait("file-backed PUT to pause") { transport.hasPendingTransfers }
        paused.pauseAll()
        BackgroundHTTP.release()
        try await wait("cancelled transfer settles") { !paused.running }
        paused.enteredForeground()
        precondition(paused.items[0].phase == .paused && !paused.running)
        paused.resume(paused.items[0].id)
        try await wait("explicit resume completes") { !paused.running }
        precondition(paused.items[0].phase == .complete)

        BackgroundHTTP.reset(hold: "/parts/")
        let immediate = try queue("immediate-resume")
        immediate.retryInterrupted()
        try await wait("transfer to immediately resume") { BackgroundHTTP.waiting() }
        immediate.enteredBackground(); immediate.pauseAll(); immediate.retryInterrupted()
        BackgroundHTTP.release()
        try await wait("immediate resume settles") { !immediate.running }
        precondition(immediate.items[0].phase == .complete, "pause cleanup must not cancel the new transfer")

        BackgroundHTTP.reset(hold: "/parts/")
        let cancelled = try queue("cancel")
        cancelled.retryInterrupted()
        try await wait("transfer to cancel") { BackgroundHTTP.waiting() }
        cancelled.enteredBackground(); cancelled.cancel(cancelled.items[0].id); BackgroundHTTP.release()
        try await wait("cancellation completes") { !cancelled.running }
        cancelled.enteredForeground()
        precondition(cancelled.items[0].phase == .cancelled && !cancelled.running)
        precondition(!BackgroundHTTP.captured().contains { $0.url!.path.hasSuffix("/complete") })

        BackgroundHTTP.reset(hold: "later part signatures")
        let reversible = try queue("reversible-cancellation", phases: [.ready])
        let selectionID = reversible.items[0].id
        let restricted = UploadPermissions(linkSharingAllowed: false, adminsOnly: true)
        reversible.confirm(ids: [selectionID], childIDs: [4], batchName: "First batch", archiveDate: "2026-11-29", permissions: restricted)
        try await wait("the first part is uploaded before withdrawing the task") { BackgroundHTTP.waiting() && reversible.items[0].uploadedBytes == 4 }
        reversible.restoreSelection([selectionID])
        precondition(reversible.items[0].phase == .ready && !reversible.items[0].confirmed)
        reversible.cancelSelection(selectionID)
        BackgroundHTTP.release()
        try await wait("the withdrawn upload stops") { !reversible.running }
        precondition(reversible.items[0].canRestoreSelection)
        let reopenedStore = try UploadStore(directory: root.appendingPathComponent("reversible-cancellation"))
        let reopenedSelection = UploadQueue(store: reopenedStore, serviceFactory: service)
        reopenedSelection.configure(session: session)
        precondition(reopenedSelection.items[0].canRestoreSelection)
        reopenedSelection.restoreSelection([selectionID])
        precondition(reopenedSelection.items[0].phase == .ready && !reopenedSelection.running)
        reopenedSelection.confirm(ids: [selectionID], childIDs: [7], batchName: "Later batch", archiveDate: "2026-12-01")
        try await wait("reconfirming the selection finishes the same upload") { !reopenedSelection.running }
        precondition(reopenedSelection.items[0].phase == .complete && reopenedSelection.items[0].batchName == "First batch")
        precondition(reopenedSelection.items[0].childIDs == [4] && reopenedSelection.items[0].archiveDate == "2026-11-29")
        precondition(reopenedSelection.items[0].permissions == restricted)
        let resumedRequests = BackgroundHTTP.captured()
        precondition(resumedRequests.filter { $0.url?.path == "/yearly/api/uploads/with-permissions" }.count == 1)
        precondition(resumedRequests.filter { $0.httpMethod == "PUT" && $0.url?.lastPathComponent == "1" }.count == 1)

        BackgroundHTTP.reset(hold: "/yearly/api/uploads")
        let shortLease = ExecutionLease()
        var deferredUpdates: [UploadQueue.BackgroundUpdate] = []
        let expired = try queue("expired", execution: shortLease, updates: { deferredUpdates.append($0) })
        expired.retryInterrupted()
        try await wait("control request") { BackgroundHTTP.waiting() }
        let expiredSnapshot = expired.batchProgress(for: expired.uploadGroup)
        let expiredNotices: [UploadQueue.BackgroundUpdate] = [.progress(expiredSnapshot), .waiting(remaining: 1, progress: expiredSnapshot)]
        expired.enteredBackground(); shortLease.expire(); BackgroundHTTP.release()
        try await wait("control request cancellation") { !expired.running }
        precondition(expired.items[0].phase == .queued && deferredUpdates == expiredNotices)
        expired.enteredForeground()
        try await wait("foreground recovery") { !expired.running }
        precondition(expired.items[0].phase == .complete && deferredUpdates == expiredNotices)

        BackgroundHTTP.reset(hold: "/yearly/api/uploads")
        let controlLease = ExecutionLease()
        let interrupted = try queue("saved-on-expiration", count: 4, execution: controlLease,
                                    phases: [.queued, .paused, .failed, .cancelled])
        try await wait("create request before system expiration") { BackgroundHTTP.waiting() }
        interrupted.enteredBackground()
        controlLease.expire()
        let savedStore = try UploadStore(directory: root.appendingPathComponent("saved-on-expiration"))
        let saved = try JSONDecoder().decode([UploadItem].self, from: Data(contentsOf: savedStore.manifest))
        precondition(saved.map(\.phase) == [.queued, .paused, .failed, .cancelled])
        precondition(saved.map(\.id) == interrupted.items.map(\.id) && saved[0].requestStarted)
        let savedOriginal = try savedStore.file(saved[0].resources[0], itemID: saved[0].id)
        precondition(FileManager.default.fileExists(atPath: savedOriginal.path))
        try await wait("expired control worker stops") { !interrupted.running }
        BackgroundHTTP.release()
        let reopened = UploadQueue(store: savedStore, backgroundExecution: ExecutionLease(), backgroundTransport: transport, serviceFactory: service)
        reopened.configure(session: session)
        try await wait("cold launch resumes only the confirmed waiting upload") { !reopened.running }
        precondition(reopened.items.map(\.phase) == [.complete, .paused, .failed, .cancelled])
        let createKeys = BackgroundHTTP.captured().filter { $0.url!.path == "/yearly/api/uploads" }.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        precondition(createKeys.count == 2 && createKeys.allSatisfy { $0 == saved[0].id.uuidString.lowercased() })

        BackgroundHTTP.reset(hold: "later part signatures")
        let signingLease = ExecutionLease()
        var signingUpdates: [UploadQueue.BackgroundUpdate] = []
        let signing = try queue("expire-during-sign", execution: signingLease, phases: [.queued],
                               updates: { signingUpdates.append($0) })
        var backgroundWake: Date?
        signing.scheduleBackgroundWake = { backgroundWake = $0 }
        try await wait("request for the second part signature") { BackgroundHTTP.waiting() && signing.items[0].uploadedBytes == 4 }
        let signingSnapshot = signing.batchProgress(for: signing.uploadGroup)
        signing.enteredBackground()
        signingLease.expire()
        precondition(signing.items[0].phase == .queued && signing.items[0].uploadedBytes == 4)
        precondition(signingSnapshot.bytes.processed == 4)
        precondition(signingUpdates == [.progress(signingSnapshot), .waiting(remaining: 1, progress: signingSnapshot)])
        precondition(backgroundWake != nil && !transport.hasPendingTransfers,
                     "A revoked signing lease must have a background wake even with no active daemon PUT")
        signing.setBackgroundRetryExecution(true) // The system can wake us before the old worker unwinds.
        BackgroundHTTP.release()
        try await wait("background wake continues from the saved server part") { !signing.running }
        precondition(signing.items[0].phase == .complete)
        precondition(signingUpdates.last == .finished(completed: 1, interrupted: 0))
        signing.setBackgroundRetryExecution(false)
        precondition(backgroundWake == nil)
        let firstPartRequests = BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" && $0.url!.lastPathComponent == "1" }
        precondition(firstPartRequests.count == 1)

        BackgroundHTTP.reset(hold: "/yearly/api/uploads")
        let extensionQueue = try queue("extension", count: 2, extensionMode: true)
        extensionQueue.retryInterrupted()
        try await wait("extension control request") { BackgroundHTTP.waiting() }
        extensionQueue.enteredBackground()
        precondition(extensionQueue.items.map(\.phase) == [.uploading, .queued] && !transport.hasPendingTransfers)
        BackgroundHTTP.release()
        try await wait("extension completes while its host still runs it") { !extensionQueue.running }
        precondition(extensionQueue.items.allSatisfy { $0.phase == .complete })

        BackgroundHTTP.reset()
        let damaged = try queue("one-damaged-original", count: 4)
        let damagedCopy = damaged.previewFile(for: damaged.items[1])!
        let validBytes = try Data(contentsOf: damagedCopy)
        try Data("changed".utf8).write(to: damagedCopy)
        damaged.resumePausedUploads()
        try await wait("one bad local original does not stop other uploads") { !damaged.running }
        precondition(damaged.items.map(\.phase) == [.complete, .failed, .complete, .complete])
        try validBytes.write(to: damagedCopy)
        damaged.resume(damaged.items[1].id)
        try await wait("the repaired original can be retried independently") { !damaged.running }
        precondition(damaged.items.allSatisfy { $0.phase == .complete })

        BackgroundHTTP.reset()
        BackgroundHTTP.rejectPUT = true
        var failureUpdates: [UploadQueue.BackgroundUpdate] = []
        let failure = try queue("failure", updates: { failureUpdates.append($0) })
        failure.retryInterrupted(); failure.enteredBackground()
        try await wait("failed PUT") { !failure.running }
        precondition(failure.items[0].phase == .failed && !failure.items[0].resources[0].complete)
        precondition(failureUpdates.last == .finished(completed: 0, interrupted: 1))
        precondition(!BackgroundHTTP.captured().contains { $0.url!.path.hasSuffix("/complete") })
        BackgroundHTTP.rejectPUT = false
        failure.retryInterrupted()
        try await wait("failed PUT retry") { !failure.running }
        precondition(failure.items[0].phase == .complete)
        BackgroundHTTP.reset()
        let restored = try queue("restore-confirmed", count: 3, phases: [.uploading, .paused, .failed])
        try await wait("confirmed transfer automatically resumes after relaunch") { !restored.running }
        precondition(restored.items.map(\.phase) == [.complete, .paused, .failed], "explicit interruption must remain visible after relaunch")
        restored.retryInterrupted()
        try await wait("bulk retry resumes paused and failed tasks") { !restored.running }
        precondition(restored.items.allSatisfy { $0.phase == .complete })

        BackgroundHTTP.reset(hold: "/parts/")
        var notifications: [UploadQueue.BackgroundUpdate] = []
        let mixed = try queue("mixed-notification", count: 2, phases: [.queued, .queued], updates: { notifications.append($0) })
        try await wait("both files have uploads in flight before the scene changes") {
            BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 4
        }
        let mixedSnapshot = mixed.batchProgress(for: mixed.uploadGroup)
        mixed.enteredBackground()
        try await wait("background session owns the first four PUTs") { BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 8 }
        mixed.enteredForeground()
        try await wait("foreground session takes back the four PUTs") { BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 12 }
        mixed.enteredBackground()
        try await wait("second switch returns the same PUTs to the daemon") { BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 16 }
        precondition(notifications == [.progress(mixedSnapshot)], "Switching scenes must not repeat identical progress notices")
        BackgroundHTTP.putError = .badURL
        BackgroundHTTP.putErrorPath = "/parts/\(mixed.items[1].id.uuidString.lowercased())-original/1"
        BackgroundHTTP.release()
        try await wait("the daemon finishes the mixed batch") { !mixed.running }
        precondition(mixed.items.map(\.phase) == [.complete, .failed])
        precondition(notifications.dropFirst() == [.finished(completed: 1, interrupted: 1)])

        BackgroundHTTP.reset(hold: "-original/1")
        let progressStore = try UploadStore(directory: root.appendingPathComponent("persisted-batch"))
        let phases: [UploadPhase] = [.complete, .complete, .paused]
        let earlierConfirmation = UploadConfirmation(id: UUID(), order: 1)
        let currentConfirmation = UploadConfirmation(id: UUID(), order: 2)
        let progressItems = try phases.enumerated().map { index, phase in
            var item = UploadItem(assetIdentifier: "batch-\(index)", site: site.url.absoluteString, ownerID: 1,
                                  name: "item-\(index)", mediaType: "photo", phase: phase)
            item.confirmed = true
            // Even a repeated name must not pull another confirmation into the progress bar.
            item.batchName = "Same name"
            item.confirmation = index == 0 ? earlierConfirmation : currentConfirmation
            item.resources = [try original("original", data: Data("synthetic-original-\(index)".utf8), item: item, store: progressStore)]
            return item
        }
        try progressStore.save(progressItems)
        var progressUpdates: [UploadQueue.BackgroundUpdate] = []
        let progressQueue = UploadQueue(store: progressStore, backgroundExecution: ExecutionLease(), backgroundTransport: transport,
                                        reportBackgroundUpdate: { progressUpdates.append($0) }, serviceFactory: service)
        progressQueue.configure(session: session)
        let currentIDs = Set(progressItems.suffix(2).map(\.id))
        let savedProgress = progressQueue.batchProgress(for: currentIDs)
        precondition(progressQueue.uploadGroup == currentIDs)
        precondition(savedProgress.completed == 1 && savedProgress.total == 2)
        precondition(savedProgress.bytes.processed == progressItems[1].size)
        progressQueue.resumePausedUploads()
        progressQueue.enteredBackground()
        precondition(progressUpdates == [.progress(savedProgress)])
        try await wait("the same background batch reports a newly confirmed part before it finishes") {
            guard case .progress(let update, _) = progressUpdates.last, update.bytes.processed > savedProgress.bytes.processed else { return false }
            return update.completed == 1 && update.total == 2 && progressQueue.items[2].uploadedBytes > 0
        }
        progressQueue.enteredForeground()
        progressQueue.pauseUploads()
        try await wait("the confirmed part is persisted before the process restarts") { !progressQueue.running }
        BackgroundHTTP.release()
        let beforeRestart = progressQueue.batchProgress(for: currentIDs)
        let restarted = UploadQueue(store: progressStore, backgroundExecution: ExecutionLease(), backgroundTransport: transport, serviceFactory: service)
        restarted.configure(session: session)
        precondition(restarted.uploadGroup == currentIDs && restarted.items[2].phase == .paused)
        precondition(beforeRestart.bytes.processed > savedProgress.bytes.processed && beforeRestart.bytes.fraction! < 1)
        precondition(restarted.batchProgress(for: currentIDs) == beforeRestart,
                     "Relaunch must keep both the completed item and the partly uploaded original in the batch progress")

        BackgroundHTTP.reset(hold: "/parts/")
        let handoffLease = ExecutionLease()
        var handoffUpdates: [UploadQueue.BackgroundUpdate] = []
        let handoff = try queue("daemon-during-expiration", live: true, count: 2, execution: handoffLease,
                                phases: [.queued, .queued], updates: { handoffUpdates.append($0) })
        try await wait("direct PUTs for both Live Photos before expiration") {
            BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 4
        }
        handoff.prepareForBackground()
        let handoffSnapshot = handoff.batchProgress(for: handoff.uploadGroup)
        handoff.enteredBackground()
        try await wait("background daemon has all outstanding parts before the lease expires") {
            transport.hasPendingTransfers && BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 8
        }
        precondition(transport.hasPendingTransfers && handoffLease.expiration != nil)
        handoffLease.expire()
        precondition(handoff.items.map(\.phase) == [.uploading, .uploading] && handoffUpdates == [.progress(handoffSnapshot)])
        BackgroundHTTP.release()
        try await wait("daemon completes both Live Photos after the app's lease expires") { !handoff.running }
        precondition(handoff.items.allSatisfy { $0.phase == .complete && $0.resources.count == 2 && $0.resources.allSatisfy(\.complete) })
        precondition(handoffUpdates.last == .finished(completed: 2, interrupted: 0))
        let handedOffPartCount = handoff.items.flatMap(\.resources).reduce(0) { $0 + Int(($1.size + 3) / 4) }
        precondition(BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 4 + handedOffPartCount,
                     "Lease expiration must not replay handed-off PUTs")

        BackgroundHTTP.reset()
        BackgroundHTTP.putError = .unknown // A real background URLSession can return NSURLErrorDomain -1.
        var unavailableUpdates: [UploadQueue.BackgroundUpdate] = []
        let unavailable = try queue("daemon-unavailable", count: 2, phases: [.queued, .paused], retryDelay: { _ in 0.5 },
                                    updates: { unavailableUpdates.append($0) })
        var scheduledRetry: Date?
        unavailable.scheduleBackgroundWake = { scheduledRetry = $0 }
        unavailable.enteredBackground()
        try await wait("daemon retries finish and the queue is saved") { !unavailable.running && unavailable.items[0].retry != nil }
        precondition(unavailable.items.map(\.phase) == [.queued, .paused])
        precondition(scheduledRetry == unavailable.items[0].retry?.notBefore)
        precondition(unavailableUpdates.count == 1, "A queued retry must retain its progress notice until more work is confirmed")
        let attempts = Dictionary(grouping: BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }, by: { $0.url!.lastPathComponent })
        unavailable.resumeDeferredWork()
        precondition(Set(attempts.keys) == ["1", "2"] && attempts.values.map(\.count).max() == 3)
        precondition(!unavailable.running, "A completion wake cannot loop on daemon errors")
        BackgroundHTTP.putError = nil
        try await wait("the saved item retries while still in the background") { unavailable.items[0].phase == .complete }
        precondition(unavailable.items.map(\.phase) == [.complete, .paused])
        precondition(unavailable.items[0].retry == nil && scheduledRetry == nil)
        precondition(unavailableUpdates.last == .finished(completed: 1, interrupted: 1))

        BackgroundHTTP.reset()
        var foregroundRetry: UploadQueue? = try queue("foreground-network-retry", count: 2, phases: [.queued, .queued], retryDelay: { _ in 0.7 })
        let interruptedID = foregroundRetry!.items[0].id
        BackgroundHTTP.putError = .networkConnectionLost
        BackgroundHTTP.putErrorPath = "\(interruptedID.uuidString.lowercased())-original/1"
        try await wait("only the interrupted file waits; the other file finishes") {
            foregroundRetry?.items[0].retry != nil && foregroundRetry?.items[1].phase == .complete && foregroundRetry?.running == false
        }
        let retriedStore = try UploadStore(directory: root.appendingPathComponent("foreground-network-retry"))
        let savedRetry = try retriedStore.load(resumeActiveWork: true)[0]
        precondition(savedRetry.retry?.attempt == 1 && savedRetry.phase == .queued && savedRetry.uploadedBytes > 0)
        foregroundRetry = nil
        BackgroundHTTP.putError = nil
        let reopenedRetry = UploadQueue(store: retriedStore, backgroundExecution: ExecutionLease(), backgroundTransport: transport,
                                       serviceFactory: service)
        reopenedRetry.configure(session: session)
        try await wait("relaunch automatically reconciles completed parts and resumes") { reopenedRetry.items[0].phase == .complete }
        let resumedPUTs = BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" && $0.url!.path.contains(interruptedID.uuidString.lowercased()) }
        precondition(resumedPUTs.filter { $0.url!.lastPathComponent == "1" }.count == 4)
        let remainingPartCount = Int((savedRetry.size + 3) / 4) - 1
        let otherPUTs = resumedPUTs.filter { $0.url!.lastPathComponent != "1" }
        precondition(otherPUTs.count == remainingPartCount)

        BackgroundHTTP.reset(hold: "/parts/")
        let preparations = [UploadPhase.preparing, .selected, .paused].enumerated().map { index, phase in
            UploadItem(assetIdentifier: "library-\(index)", site: site.url.absoluteString, ownerID: 1,
                       name: "original-\(index)", mediaType: "photo", phase: phase)
        }
        let gate = PreparationGate(), concurrentLease = ExecutionLease()
        var concurrentUpdates: [UploadQueue.BackgroundUpdate] = []
        let concurrent = try queue("concurrent", count: 2, execution: concurrentLease, phases: [.queued, .queued],
                                   preparations: preparations, prepareOriginals: { item, store, allowICloud, progress in
            precondition(!allowICloud)
            progress(4, 8, "Synthetic original", nil)
            try await gate.wait(for: item.id)
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            prepared.phase = .ready
            return prepared
        }, updates: { concurrentUpdates.append($0) })
        let uploadIDs = concurrent.items.suffix(2).map { $0.id.uuidString.lowercased() }
        let firstOriginal = preparations[0].id
        let secondOriginal = preparations[1].id
        precondition(concurrent.uploadGroup == Set(concurrent.items.suffix(2).map(\.id)),
                     "The restored progress includes all queued uploads")
        try await wait("preparation and the first PUT both start after queue recovery") {
            concurrent.preparations[firstOriginal]?.bytesRead == 4 && BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" }.count == 4
        }
        precondition(concurrent.items.map(\.phase) == [.preparing, .selected, .paused, .uploading, .uploading])
        let startedAt = concurrent.preparations[firstOriginal]!.startedAt
        concurrent.pause(firstOriginal)
        concurrent.resume(firstOriginal)
        try await wait("an immediate preparation retry does not cancel the PUT") {
            concurrent.preparations[firstOriginal]?.bytesRead == 4 && concurrent.preparations[firstOriginal]?.startedAt != startedAt
        }
        precondition(concurrent.items[3].phase == .uploading)
        concurrent.enteredBackground()
        try await wait("active transfer is handed to the daemon") { transport.hasPendingTransfers }
        BackgroundHTTP.release()
        try await wait("both uploads finish while preparation stays blocked") {
            concurrentUpdates.last == .finished(completed: 2, interrupted: 0)
        }
        precondition(concurrent.items.map(\.phase) == [.preparing, .selected, .paused, .complete, .complete])
        precondition(concurrent.running && concurrentLease.expiration != nil)
        let created = BackgroundHTTP.captured().compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        precondition(created.count == uploadIDs.count && Set(created) == Set(uploadIDs), "Each selected file has one create request")
        concurrent.enteredForeground()
        await gate.open(firstOriginal)
        try await wait("next original starts when the first is ready") {
            concurrent.items[0].phase == .ready && concurrent.preparations[secondOriginal] != nil
        }
        precondition(!concurrent.items[0].confirmed)
        concurrent.confirm(ids: [firstOriginal, secondOriginal], childIDs: [], batchName: "", archiveDate: nil)
        try await wait("a newly confirmed original uploads during the next preparation") {
            concurrent.items[0].phase == .complete
        }
        precondition(concurrent.items[1].phase == .preparing && !concurrent.items[1].confirmed)
        await gate.open(secondOriginal)
        try await wait("preparation completes independently") { !concurrent.running }
        precondition(concurrent.items.map(\.phase) == [.complete, .ready, .paused, .complete, .complete])

        BackgroundHTTP.reset()
        let cloudVideo = UploadItem(assetIdentifier: "cloud-video", site: site.url.absoluteString, ownerID: 1,
                                    name: "cloud.mov", mediaType: "video")
        let cloudPhoto = UploadItem(assetIdentifier: "cloud-photo", site: site.url.absoluteString, ownerID: 1,
                                    name: "cloud.jpg", mediaType: "photo")
        let laterCloudPhoto = UploadItem(assetIdentifier: "cloud-later", site: site.url.absoluteString, ownerID: 1,
                                         name: "cloud-later.jpg", mediaType: "photo")
        let localPhoto = UploadItem(assetIdentifier: "local-photo", site: site.url.absoluteString, ownerID: 1,
                                     name: "local.jpg", mediaType: "photo")
        let networkRequiredCode = PHPhotosError.Code.networkAccessRequired.rawValue
        let photosError = NSError(domain: PHPhotosError.errorDomain, code: networkRequiredCode)
        let requiresICloud = PhotoOriginals.ICloudRequired(from: photosError)!
        let otherError = NSError(domain: NSURLErrorDomain, code: networkRequiredCode)
        precondition(PhotoOriginals.ICloudRequired(from: otherError) == nil)
        let cloudGate = PreparationGate()
        let cloudQueue = try queue("icloud-preparation", count: 0, preparations: [cloudVideo, cloudPhoto, laterCloudPhoto, localPhoto],
                                   prepareOriginals: { item, store, allowICloud, progress in
            if item.assetIdentifier.hasPrefix("cloud-") {
                guard allowICloud else { throw requiresICloud }
                progress(0, 16, "iCloud download", 0.3)
                try await cloudGate.wait(for: item.id)
            } else {
                precondition(!allowICloud)
            }
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            prepared.phase = .ready
            return prepared
        })
        try await wait("local original gets past downloading and waiting iCloud items") {
            cloudQueue.items.map(\.phase) == [.preparing, .preparing, .waitingForICloud, .ready] &&
                cloudQueue.preparations[cloudVideo.id]?.iCloudFraction == 0.3 &&
                cloudQueue.preparations[cloudPhoto.id]?.iCloudFraction == 0.3
        }
        precondition(cloudQueue.preparations.count == 2)
        let cloudStore = try UploadStore(directory: root.appendingPathComponent("icloud-preparation"))
        let restoredCloudQueue = try cloudStore.load(resumeActiveWork: true)
        precondition(restoredCloudQueue.map(\.phase) == [.selected, .selected, .waitingForICloud, .ready])
        cloudQueue.confirm(ids: [localPhoto.id], childIDs: [], batchName: "", archiveDate: nil)
        try await wait("the local original uploads before iCloud finishes") { cloudQueue.items[3].phase == .complete }
        await cloudGate.open(cloudPhoto.id)
        try await wait("another iCloud original becomes ready while the large video downloads") {
            cloudQueue.items.map(\.phase) == [.preparing, .ready, .preparing, .complete] &&
                cloudQueue.preparations[laterCloudPhoto.id]?.iCloudFraction == 0.3
        }
        cloudQueue.pause(cloudVideo.id)
        try await wait("pausing the video leaves the other iCloud download running") {
            cloudQueue.items.map(\.phase) == [.paused, .ready, .preparing, .complete] &&
                cloudQueue.preparations[cloudVideo.id] == nil
        }
        cloudQueue.resume(cloudVideo.id)
        try await wait("the video resumes using the free iCloud slot") {
            cloudQueue.preparations[cloudVideo.id]?.iCloudFraction == 0.3 && cloudQueue.items[2].phase == .preparing
        }
        await cloudGate.open(laterCloudPhoto.id)
        await cloudGate.open(cloudVideo.id)
        try await wait("the remaining iCloud originals finish preparation") { !cloudQueue.running }
        precondition(cloudQueue.items.map(\.phase) == [.ready, .ready, .ready, .complete] && cloudQueue.preparations.isEmpty)

        BackgroundHTTP.reset()
        let priorityOriginals = [
            ("earlier-cloud", UploadPhase.waitingForICloud, false),
            ("second-cloud", .waitingForICloud, false),
            ("earlier-local", .selected, false),
            ("confirmed-cloud", .waitingForICloud, true),
            ("confirmed-local", .selected, true),
        ].map { name, phase, confirmed in
            UploadItem(assetIdentifier: name, site: site.url.absoluteString, ownerID: 1,
                       name: "\(name).jpg", mediaType: "photo", phase: phase, confirmed: confirmed)
        }
        let priorityGate = PreparationGate()
        let priorityQueue = try queue("confirmed-preparation-priority", count: 0, preparations: priorityOriginals,
                                      prepareOriginals: { item, store, allowICloud, _ in
            if allowICloud || item.confirmed { try await priorityGate.wait(for: item.id) }
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            prepared.phase = .ready
            return prepared
        })
        try await wait("confirmed originals get the first local and iCloud slots") {
            priorityQueue.items.map(\.phase) == [.preparing, .waitingForICloud, .selected, .preparing, .preparing]
        }
        await priorityGate.open(priorityOriginals[4].id)
        try await wait("the confirmed local original uploads while other cloud originals prepare") {
            priorityQueue.items.map(\.phase) == [.preparing, .waitingForICloud, .ready, .preparing, .complete]
        }
        for item in priorityOriginals { await priorityGate.open(item.id) }
        try await wait("waiting unconfirmed originals still get their slots without uploading") { !priorityQueue.running }
        precondition(priorityQueue.items.map(\.phase) == [.ready, .ready, .ready, .complete, .complete])

        BackgroundHTTP.reset()
        let batchOriginals = ["first", "review", "returned", "excluded"].map { name in
            UploadItem(assetIdentifier: "batch-\(name)", site: site.url.absoluteString, ownerID: 1,
                       name: "\(name).jpg", mediaType: "photo")
        }
        let automaticIDs = Set(batchOriginals.prefix(3).map(\.id))
        let batchGate = PreparationGate()
        let prepareBatchOriginal: UploadQueue.PrepareOriginals = { item, store, _, _ in
            if item.name != "excluded.jpg" { try await batchGate.wait(for: item.id) }
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            if item.name == "review.jpg" { prepared.warning = "编辑版本需要确认" }
            prepared.phase = .ready
            return prepared
        }
        let automatic = try queue("upload-as-prepared", count: 0, preparations: batchOriginals, prepareOriginals: prepareBatchOriginal)
        try await wait("upload can be confirmed while the first original is already preparing") { automatic.items[0].phase == .preparing }
        automatic.confirm(ids: automaticIDs, childIDs: [5, 2], batchName: "  家庭照片  ", archiveDate: "2026-12-01",
                          permissions: UploadPermissions(linkSharingAllowed: false, adminsOnly: true), includePreparing: true)
        precondition(automatic.activeConfirmedUploadIDs == automaticIDs && automatic.uploadGroup == automaticIDs)
        precondition(automatic.items.prefix(3).allSatisfy { $0.phase.needsPreparation } && BackgroundHTTP.captured().isEmpty)
        let automaticStore = try UploadStore(directory: root.appendingPathComponent("upload-as-prepared"))
        let savedAutomatic = try automaticStore.load(resumeActiveWork: true)
        precondition(savedAutomatic[0].phase == .selected && savedAutomatic[0].confirmed && !savedAutomatic[3].confirmed)
        await batchGate.open(batchOriginals[0].id)
        try await wait("the first prepared original uploads while the next is still preparing") {
            automatic.items[0].phase == .complete && automatic.items[1].phase == .preparing
        }
        let uploaded = automatic.items[0]
        precondition(uploaded.batchName == "家庭照片" && uploaded.childIDs == [2, 5] && uploaded.archiveDate == "2026-12-01")
        precondition(uploaded.permissions == UploadPermissions(linkSharingAllowed: false, adminsOnly: true))
        automatic.pauseUploads()
        precondition(automatic.activeConfirmedUploadIDs.isEmpty && automatic.pausedConfirmedUploadIDs.count == 2)
        precondition(automatic.items[1].phase == .paused && automatic.items[2].phase == .paused)
        automatic.resumePausedUploads()
        await batchGate.open(batchOriginals[1].id)
        try await wait("an original with a warning needs approval while the next one prepares") {
            automatic.items[1].awaitsOriginalApproval && automatic.items[2].phase == .preparing
        }
        automatic.restoreSelection([batchOriginals[2].id])
        precondition(!automatic.items[2].confirmed && automatic.items[2].phase == .preparing)
        await batchGate.open(batchOriginals[2].id)
        try await wait("the returned and unselected originals prepare without sending") { !automatic.running }
        precondition(automatic.items.map(\.phase) == [.complete, .ready, .ready, .ready])
        precondition(BackgroundHTTP.captured().filter { $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/with-permissions") == true }.count == 1)
        let review = try automaticStore.load(resumeActiveWork: true)[1]
        precondition(review.awaitsOriginalApproval && review.batchName == "家庭照片")
        automatic.approvePreparedUpload(review.id)
        try await wait("approval uploads the warned original with the confirmed batch settings") { automatic.items[1].phase == .complete }
        precondition(automatic.items[1].archiveDate == "2026-12-01" && automatic.items[1].permissions == uploaded.permissions)

        BackgroundHTTP.reset()
        let recoveredAutomatic = try queue("restore-upload-as-prepared", count: 0, preparations: [savedAutomatic[0]],
                                           prepareOriginals: prepareBatchOriginal)
        try await wait("reopening a confirmed preparation starts its upload") { recoveredAutomatic.items[0].phase == .complete }
        precondition(recoveredAutomatic.items[0].childIDs == [2, 5] && recoveredAutomatic.items[0].batchName == "家庭照片")

        BackgroundHTTP.reset(hold: "/parts/")
        let spaceStore = try UploadStore(directory: root.appendingPathComponent("preparation-space"))
        var recovered = UploadItem(assetIdentifier: "space-video", site: site.url.absoluteString, ownerID: 1,
                                   name: "space-video.mov", mediaType: "video", phase: .failed,
                                   message: OriginalSpaceRequired.previousFailureMessages.sorted()[0],
                                   sourceByteCount: 512 * 1024, batchName: "保留原批次", confirmed: true)
        recovered.archiveDate = "2026-12-01"
        let small = UploadItem(assetIdentifier: "space-photo", site: site.url.absoluteString, ownerID: 1,
                               name: "space-photo.jpg", mediaType: "photo", sourceByteCount: 64 * 1024)
        let denied = UploadItem(assetIdentifier: "space-denied", site: site.url.absoluteString, ownerID: 1,
                                name: "denied.jpg", mediaType: "photo", phase: .failed, message: "无法访问所选照片。")
        var releasing = UploadItem(assetIdentifier: "releasing", site: site.url.absoluteString, ownerID: 1,
                                  name: "releasing.jpg", mediaType: "photo", phase: .queued, confirmed: true)
        releasing.resources = [try original("original", data: Data("releasing".utf8), item: releasing, store: spaceStore)]
        let oldCache = spaceStore.itemDirectory(releasing.id).appendingPathComponent("padding")
        try Data().write(to: oldCache)
        let padding = try FileHandle(forWritingTo: oldCache)
        try padding.truncate(atOffset: 256 * 1024)
        try padding.close()
        try spaceStore.save([recovered, small, denied, releasing])
        let filler = spaceStore.directory.appendingPathComponent("filler")
        try Data().write(to: filler)
        let fill = try FileHandle(forWritingTo: filler)
        let used = try spaceStore.cacheBytes()
        try fill.truncate(atOffset: UInt64(UploadStore.cacheLimit - used + 4096))
        let storageQueue = UploadQueue(store: spaceStore, backgroundExecution: ExecutionLease(), backgroundTransport: transport,
                                       prepareOriginals: { item, store, _, _ in
            try store.beginOriginalWrite(minimumBytes: item.sourceByteCount ?? 1)
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            prepared.phase = .ready
            return prepared
        }, serviceFactory: service)
        storageQueue.configure(session: session)
        try await wait("a full cache holds preparations while an existing upload continues") {
            storageQueue.preparationsWaitingForSpace == [recovered.id, small.id] && BackgroundHTTP.waiting()
        }
        precondition(storageQueue.items[0].confirmed && storageQueue.items[0].phase == .selected)
        precondition(storageQueue.items[2].phase == .failed && storageQueue.preparations.isEmpty)
        BackgroundHTTP.release()
        try await wait("an upload frees enough space for a later small file") {
            storageQueue.items[3].phase == .complete && storageQueue.items[1].phase == .ready &&
                storageQueue.preparationsWaitingForSpace == [recovered.id]
        }
        precondition(!storageQueue.items[1].confirmed, "Space recovery must not confirm uploads")
        try fill.truncate(atOffset: 0)
        try fill.close()
        storageQueue.enteredForeground()
        try await wait("the recovered confirmed original uploads when space returns") { storageQueue.items[0].phase == .complete }
        precondition(storageQueue.items[0].batchName == "保留原批次" && storageQueue.items[0].archiveDate == "2026-12-01")

        let fullStore = try UploadStore(directory: root.appendingPathComponent("newly-full-preparation"))
        let pendingOriginals = ["first", "second", "third"].map { name in
            UploadItem(assetIdentifier: "full-\(name)", site: site.url.absoluteString, ownerID: 1, name: name, mediaType: "photo")
        }
        let fullFile = fullStore.directory.appendingPathComponent("filler")
        try Data().write(to: fullFile)
        let fullHandle = try FileHandle(forWritingTo: fullFile)
        try fullHandle.truncate(atOffset: UInt64(UploadStore.cacheLimit))
        try fullHandle.close()
        try fullStore.save(pendingOriginals)
        let fullQueue = UploadQueue(store: fullStore, backgroundExecution: ExecutionLease(), prepareOriginals: { _, store, _, _ in
            try store.beginOriginalWrite()
            preconditionFailure("A full cache must stop before reading original data")
        }, serviceFactory: service)
        fullQueue.configure(session: session)
        try await wait("the first space error parks all pending originals without per-file retries") {
            fullQueue.preparationsWaitingForSpace == Set(pendingOriginals.map(\.id))
        }
        fullQueue.enteredForeground()
        precondition(fullQueue.items.map(\.phase) == [.selected, .selected, .selected] && !fullQueue.running)
        precondition(fullQueue.items.map(\.minimumPreparationBytes) == [1, nil, nil])
        fullQueue.pauseAll()

        BackgroundHTTP.reset(hold: "later part signatures")
        let waitingOriginal = UploadItem(assetIdentifier: "waiting-original", site: site.url.absoluteString, ownerID: 1,
                                         name: "waiting-original", mediaType: "photo", phase: .selected)
        let pauseGate = PreparationGate()
        let pausedUploads = try queue("pause-uploads-only", count: 3, phases: [.queued, .queued, .failed],
                                      preparations: [waitingOriginal], prepareOriginals: { item, store, allowICloud, progress in
            precondition(!allowICloud)
            progress(4, 8, "Synthetic original", nil)
            try await pauseGate.wait(for: item.id)
            var prepared = item
            prepared.resources = [try original("original", data: Data(item.name.utf8), item: item, store: store)]
            prepared.phase = .ready
            return prepared
        })
        try await wait("preparation and the second part signature before pausing uploads") {
            pausedUploads.preparations[waitingOriginal.id]?.bytesRead == 4 && BackgroundHTTP.waiting() && pausedUploads.items[1].uploadedBytes == 4
        }
        precondition(pausedUploads.items[1].uploadedBytes == 4)
        let firstUploadID = pausedUploads.items[1].id
        pausedUploads.pauseUploads()
        precondition(pausedUploads.activeConfirmedUploadIDs.isEmpty && pausedUploads.pausedConfirmedUploadIDs.count == 2)
        precondition(pausedUploads.items.map(\.phase) == [.preparing, .paused, .paused, .failed])
        let pauseStore = try UploadStore(directory: root.appendingPathComponent("pause-uploads-only"))
        let persistedPause = try pauseStore.load(resumeActiveWork: true)
        precondition(persistedPause.map(\.phase) == [.selected, .paused, .paused, .failed])
        precondition(persistedPause[1].uploadedBytes == 4)
        pausedUploads.enteredForeground()
        BackgroundHTTP.release()
        await pauseGate.open(waitingOriginal.id)
        try await wait("preparation completes while uploads stay paused") { !pausedUploads.running }
        precondition(pausedUploads.items.map(\.phase) == [.ready, .paused, .paused, .failed])
        pausedUploads.resumePausedUploads()
        try await wait("explicit resume uploads both paused files") { !pausedUploads.running }
        precondition(pausedUploads.items.map(\.phase) == [.ready, .complete, .complete, .failed])
        let firstPartPath = "/parts/\(firstUploadID.uuidString.lowercased())-original/1"
        let firstPartPuts = BackgroundHTTP.captured().filter { $0.httpMethod == "PUT" && $0.url?.path == firstPartPath }
        precondition(firstPartPuts.count == 1, "Pausing must preserve server-confirmed parts")

        BackgroundHTTP.reset(hold: "/complete")
        let overlaps = try UploadStore(directory: root.appendingPathComponent("overlapping"))
        let entries = try (101...104).map { number in
            var item = UploadItem(assetIdentifier: "\(number)", site: site.url.absoluteString, ownerID: 1,
                                  name: "photo-\(number)", mediaType: "photo", phase: .ready)
            item.resources = [try original("original", data: Data("photo-\(number)".utf8), item: item, store: overlaps)]
            BackgroundHTTP.lock.withLock { BackgroundHTTP.receiptIDs[item.id.uuidString.lowercased()] = number }
            return item
        }
        try overlaps.save(entries)
        let overlapping = UploadQueue(store: overlaps, serviceFactory: service)
        overlapping.configure(session: session)
        overlapping.confirm(ids: Set(entries.prefix(2).map(\.id)), childIDs: [], batchName: "海边", archiveDate: nil)
        try await wait("first confirmation still in flight") { BackgroundHTTP.waiting() }
        overlapping.confirm(ids: [entries[2].id], childIDs: [], batchName: "海边", archiveDate: nil)
        precondition(overlapping.uploadGroup.count == 3)
        BackgroundHTTP.release()
        try await wait("both confirmations complete") { !overlapping.running && overlapping.items[2].isTerminal }
        let finished = try overlaps.load()
        precondition(finished.allSatisfy { $0.notificationBatch == nil })
        let results = UploadResult.settled(in: finished, admin: false)
        precondition(results.map(\.ids) == [[103], [101, 102]] && results.map(\.number) == [2, 1])
        var resumed = finished
        resumed[0].inUploadBatch = nil
        resumed[2].inUploadBatch = nil
        precondition(UploadResult.settled(in: resumed, admin: true).map(\.ids) == [[101, 102]])
        var mixedResults = finished
        mixedResults[0].phase = .failed
        mixedResults[1].permissions = UploadPermissions(linkSharingAllowed: false, adminsOnly: true)
        let restrictedResults = UploadResult.settled(in: mixedResults, admin: false)
        precondition(restrictedResults[0].failedIDs.isEmpty && restrictedResults[1].failedIDs == [entries[0].id])
        precondition(restrictedResults[1].ids.isEmpty && UploadResult.settled(in: mixedResults, admin: true)[1].ids == [102])
        overlapping.confirm(ids: [entries[3].id], childIDs: [], batchName: "", archiveDate: nil)
        try await wait("non-overlapping confirmation") { !overlapping.running && overlapping.items[3].isTerminal }
        precondition(UploadResult.settled(in: overlapping.items, admin: false).map(\.ids) == [[104]])

        BackgroundHTTP.reset(hold: "/complete")
        let batchStore = try UploadStore(directory: root.appendingPathComponent("partial-batch"))
        let pair = try ["first-item.heic", "duplicate-item.heic"].map { name in
            var item = UploadItem(assetIdentifier: name, site: site.url.absoluteString, ownerID: 1,
                                  name: name, mediaType: "photo", phase: .ready)
            item.resources = [try original("original", data: Data("same-photo".utf8), item: item, store: batchStore)]
            return item
        }
        try batchStore.save(pair)
        let grouped = UploadQueue(store: batchStore, serviceFactory: service)
        grouped.configure(session: session)
        grouped.confirm(ids: Set(pair.map(\.id)), childIDs: [], batchName: "", archiveDate: nil)
        try await wait("confirmation waits until the original is verified") { BackgroundHTTP.waiting() }
        let opening = try batchStore.load()
        let group = opening[0].notificationBatch!
        precondition(group.size == 2 && opening[1].notificationBatch == group && opening[1].phase == .skipped)
        precondition(!BackgroundHTTP.captured().contains { $0.url!.path.hasSuffix("/finish") })
        BackgroundHTTP.release()
        try await wait("one acknowledged finish for the smaller batch") {
            !grouped.running && grouped.items.allSatisfy { $0.notificationBatch == nil }
        }
        let finishPath = "/yearly/api/family/upload-batches/\(group.id.uuidString.lowercased())/finish"
        precondition(BackgroundHTTP.captured().filter { $0.url!.path == finishPath }.count == 1)
        let acknowledged = try batchStore.load()
        precondition(acknowledged.allSatisfy { $0.notificationBatch == nil })
        let partialResults = UploadResult.settled(in: acknowledged, admin: false)
        precondition(partialResults.count == 1 && partialResults[0].skipped == 1 && partialResults[0].ids == [42])

        BackgroundHTTP.reset(hold: "/api/uploads")
        BackgroundHTTP.duplicateMediaID = 901
        let duplicateStore = try UploadStore(directory: root.appendingPathComponent("duplicate-archive"))
        let selections = try ["first.heic", "copy.heic"].map { name in
            var item = UploadItem(assetIdentifier: name, site: site.url.absoluteString, ownerID: 1,
                                  name: name, mediaType: "photo", phase: .ready)
            item.resources = [try original("original", data: Data("identical-photo".utf8), item: item, store: duplicateStore)]
            return item
        }
        try duplicateStore.save(selections)
        let duplicates = UploadQueue(store: duplicateStore, serviceFactory: service)
        duplicates.configure(session: session)
        duplicates.confirm(ids: Set(selections.map(\.id)), childIDs: [], batchName: "", archiveDate: nil)
        try await wait("original task awaits the duplicate result from the server") { BackgroundHTTP.waiting() }
        let localCopy = duplicates.items[1]
        precondition(localCopy.hasDuplicateResult && localCopy.phase == .skipped)
        let linked = localCopy.originalTask(in: [selections[0].id: duplicates.items[0]])
        precondition(linked.id == selections[0].id && linked.archivedMediaID == nil)
        try duplicates.clearDuplicateRecords(for: session)
        precondition(duplicates.items.map(\.id) == selections.map(\.id))
        precondition(duplicates.items[0].phase == .uploading && !duplicates.items[1].hasVisibleDuplicateRecord)
        BackgroundHTTP.release()
        try await wait("the server's existing media ID is saved for both selections") { !duplicates.running }
        let persisted = try duplicateStore.load()
        precondition(persisted.allSatisfy(\.hasDuplicateResult) && persisted[0].archivedMediaID == 901)
        precondition(persisted[1].originalTask(in: [persisted[0].id: persisted[0]]).archivedMediaID == 901)
        precondition(persisted.filter(\.hasVisibleDuplicateRecord).map(\.id) == [selections[0].id])
        precondition(BackgroundHTTP.captured().filter { $0.httpMethod == "POST" }.count == 1)
        precondition(!BackgroundHTTP.captured().contains { $0.httpMethod == "PUT" })
        BackgroundHTTP.reset(hold: "/api/uploads")
        let replacementStore = try UploadStore(directory: root.appendingPathComponent("replacement"))
        var previous = UploadItem(assetIdentifier: "first", site: site.url.absoluteString, ownerID: 1,
                                  name: "Original.heic", mediaType: "photo", phase: .cancelled)
        previous.mediaID = 480
        previous.retainsCancelledSelection = true
        var retry = UploadItem(assetIdentifier: "second", site: site.url.absoluteString, ownerID: 1,
                               name: "Original.heic", mediaType: "photo", phase: .failed)
        retry.confirmed = true
        retry.requestStarted = true
        retry.duplicateSource = .pendingServerTask
        let originalBytes = Data("replacement-original".utf8)
        previous.resources = [try original("original", data: originalBytes, item: previous, store: replacementStore)]
        retry.resources = [try original("original", data: originalBytes, item: retry, store: replacementStore)]
        try replacementStore.save([previous, retry])
        let replacementQueue = UploadQueue(store: replacementStore, serviceFactory: service)
        replacementQueue.configure(session: session)
        precondition(replacementQueue.pendingReplacementTarget(for: retry) == 480)
        replacementQueue.replacePendingUpload(retry.id, mediaID: 481)
        precondition(!replacementQueue.running, "a stale confirmation must not submit a request")
        replacementQueue.replacePendingUpload(retry.id, mediaID: 480)
        try await wait("replacement is saved before its request") { BackgroundHTTP.waiting() }
        let replacing = try replacementStore.load()[1]
        precondition(replacing.id == retry.id && replacing.replacePendingMediaID == 480)
        let replacementBody = try JSONSerialization.jsonObject(with: replacing.body()) as? [String: Any]
        precondition(replacementBody?["replace_pending_media_id"] as? Int == 480)
        BackgroundHTTP.release()
        try await wait("confirmed replacement completes") { !replacementQueue.running }
        precondition(replacementQueue.items[1].phase == .complete)

        print("Passed background upload checks: daemon handoff, file bytes, Live Photo continuation, lease recovery, credential isolation, pause/resume, relaunch, combined notices, extension lifetime, bulk retry, local and iCloud preparation, and uploading as each original is ready.")
    }
}
