import Foundation
import CryptoKit

// Shared by the iOS client and the macOS mock tests. No Photos/UI dependency.
struct UploadFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct OriginalSpaceRequired: LocalizedError {
    let bytes: Int64
    var errorDescription: String? { "原件空间不足。请先上传已就绪文件或释放手机空间。" }

    static let previousFailureMessages: Set<String> = [
        "原件缓存达到 8 GiB 或可用空间不足 512 MiB。请先完成部分上传或删除已取消任务的缓存，再重试。",
        "原件超过剩余缓存预算。请先完成部分上传或删除已取消任务的缓存，再重试。",
    ]
}

struct UploadHTTPError: LocalizedError {
    let status: Int
    let isCloudPart: Bool
    var detail: String? = nil
    var retryAfter: TimeInterval?
    var pendingUploadMediaID: Int?
    var errorDescription: String? {
        if isCloudPart { return "云存储上传失败（\(status)），已保留分片，可重试。" }
        switch status {
        case 401: return "登录已失效，请在 App 重新登录后继续。"
        case 403: return "没有上传权限、登录账号已变化或安全校验失败，请重新登录。"
        case 400, 422: return detail ?? "上传信息不符合要求，请检查后重试。"
        case 503: return detail ?? "家庭站点暂时不可用，请稍后重试。"
        case 409: return detail ?? "服务端状态或完整性校验冲突（409），未标记成功。请核查后重试。"
        case 410: return detail ?? "上传任务已过期，请重新选择原件。"
        default: return "家庭站点请求失败（\(status)），请稍后重试。"
        }
    }
}

struct UploadRetry: Codable {
    private static let delays: [TimeInterval] = [5, 15, 30, 60, 120]

    var attempt: Int
    var notBefore: Date

    static func delay(after attempt: Int) -> TimeInterval {
        delays[min(max(1, attempt), delays.count) - 1]
    }

    static func isTransient(_ error: Error) -> Bool {
        if let http = error as? UploadHTTPError {
            return [408, 429].contains(http.status) || ((500..<600).contains(http.status) && http.status != 507)
        }
        guard let network = error as? URLError else { return false }
        return [.unknown, .cancelled, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed, .badServerResponse,
                .backgroundSessionWasDisconnected].contains(network.code)
    }
}

enum UploadPhase: String, Codable {
    case selected, waitingForICloud, preparing, ready, queued, uploading, paused, failed, complete, cancelled, skipped
    var isPendingPreparation: Bool { self == .selected || self == .waitingForICloud }
    var needsPreparation: Bool { isPendingPreparation || self == .preparing }
    var canPause: Bool { needsPreparation || self == .queued || self == .uploading }
    var label: String {
        switch self {
        case .selected: return "等待提取"
        case .waitingForICloud: return "等待从 iCloud 下载"
        case .preparing: return "准备原始资源"
        case .ready: return "待确认上传"
        case .queued: return "等待上传"
        case .uploading: return "上传中"
        case .paused: return "已暂停"
        case .failed: return "失败，可重试"
        case .complete: return "已完成"
        case .cancelled: return "已取消"
        case .skipped: return "重复已跳过"
        }
    }
}
enum UploadDuplicateSource: Codable {
    case localTask(UUID)
    case pendingServerTask
    case unavailable
}
struct RemoteUpload: Codable, Equatable {
    let id: String
    let media_id: Int
    let sha256: String
    let file_size: Int64
    let file_role: String
    let part_size: Int
    var status: String
}
struct RemotePart: Codable { let number: Int; let size: Int64 }
struct RemoteStatus: Decodable {
    let status: String
    let parts: [RemotePart]
    var uploaded: Bool? = nil
}
struct SignedUpload: Decodable {
    let url: URL
    let headers: [String: String]
}
struct UploadCreation: Decodable {
    let media_id: Int
    let tasks: [RemoteUpload]
    let duplicate: Bool?
}
struct UploadResource: Codable, Equatable {
    var role: String
    var filename: String
    var mimeType: String
    var path: String
    var size: Int64
    var sha256: String
    var crc64: String
    var task: RemoteUpload?
    var complete = false
    var uploadedBytes: Int64 = 0

    var specification: [String: Any] {
        ["file_role": role, "original_filename": filename, "mime_type": mimeType,
         "file_size": size, "sha256": sha256, "crc64": crc64]
    }
}
struct UploadPermissions: Codable, Equatable {
    var linkSharingAllowed = true
    var adminsOnly = false
}

/// One explicit confirmation, independent of the editable album label.
struct UploadNotificationBatch: Codable, Hashable {
    let id: UUID
    let size: Int
}

/// Stored independently of the server notification, which is removed on acknowledgement.
struct UploadConfirmation: Codable {
    let id: UUID
    let order: Int
}

struct UploadResult: Identifiable {
    let id: UUID
    let number: Int?
    let ids: [Int]
    let failedIDs: Set<UUID>
    let completed: Int
    let administratorsOnly: Int
    let skipped: Int
    let cancelled: Int

    static func settled(in items: [UploadItem], admin: Bool) -> [UploadResult] {
        // Resuming a failed file can reactivate a previous confirmation after a newer one ended.
        // Include its earlier successes in the receipt without restarting their transfers.
        let active = Set(items.lazy.filter { $0.confirmed && $0.inUploadBatch == true }.map(\.resultID))
        let current = items.filter { $0.confirmed && active.contains($0.resultID) }
        let groups = Dictionary(grouping: current, by: \.resultID)
        var used = Set<UUID>()
        let ordered = current.filter { used.insert($0.resultID).inserted }
            .sorted { ($0.confirmation?.order ?? 0) < ($1.confirmation?.order ?? 0) }
        return ordered.enumerated().reversed().compactMap { index, item in
            guard let group = groups[item.resultID] else { return nil }
            guard group.allSatisfy({ $0.isTerminal || $0.phase == .failed }) else { return nil }
            let completed = group.filter { $0.phase == .complete }
            var seen = Set<Int>()
            let ids = completed.filter { admin || $0.permissions?.adminsOnly != true }
                .compactMap(\.mediaID).filter { seen.insert($0).inserted }
            return UploadResult(
                id: item.resultID, number: groups.count > 1 ? index + 1 : nil,
                ids: ids, failedIDs: Set(group.filter { $0.phase == .failed }.map(\.id)),
                completed: completed.count, administratorsOnly: completed.filter { $0.permissions?.adminsOnly == true }.count,
                skipped: group.filter { $0.phase == .skipped }.count, cancelled: group.filter { $0.phase == .cancelled }.count
            )
        }
    }
}

struct UploadItem: Codable, Identifiable {
    var id = UUID()
    let assetIdentifier: String
    let site: String
    let ownerID: Int
    var name: String
    var mediaType: String
    var phase: UploadPhase = .selected
    var resources: [UploadResource] = []
    // This is JSON metadata, never a credential or a signed URL.
    var fields = Data("{}".utf8)
    var captureDate: String?
    var photoKitDate: Date?
    var warning = ""
    var message = ""
    var sourceByteCount: Int64?
    var minimumPreparationBytes: Int64?
    var childIDs: [Int] = []
    var batchName = ""
    var notificationBatch: UploadNotificationBatch?
    var confirmation: UploadConfirmation?
    fileprivate var resultID: UUID { confirmation?.id ?? id }
    var archiveDate: String?
    var permissions: UploadPermissions?
    var confirmed = false
    var inUploadBatch: Bool?
    var requestStarted = false
    var mediaID: Int?
    var duplicate = false
    var duplicateSource: UploadDuplicateSource?
    var pendingUploadMediaID: Int?
    var replacePendingMediaID: Int?
    var duplicateRecordCleared: Bool?
    var retainsCancelledSelection: Bool?
    var retry: UploadRetry?

    var isTerminal: Bool { phase == .complete || phase == .cancelled || phase == .skipped }
    var awaitsOriginalApproval: Bool { confirmed && phase == .ready && !warning.isEmpty }
    var canRestoreSelection: Bool { phase == .cancelled && retainsCancelledSelection == true }
    var hasDuplicateResult: Bool { phase == .skipped || (phase == .failed && duplicateSource != nil) }
    var hasVisibleDuplicateRecord: Bool { hasDuplicateResult && duplicateRecordCleared != true }
    var archivedMediaID: Int? { phase == .complete || phase == .skipped ? mediaID : nil }
    var size: Int64 { resources.reduce(0) { $0 + $1.size } }
    static func commonBatchName(in items: [UploadItem]) -> String? {
        guard let name = items.first?.batchName, !name.isEmpty,
              items.allSatisfy({ $0.batchName == name }) else { return nil }
        return name
    }
    var uploadedBytes: Int64 {
        if phase == .complete { return size }
        return resources.reduce(0) { $0 + ($1.complete ? $1.size : $1.uploadedBytes) }
    }
    func albumArchiveDay(timeZone: TimeZone = .current) -> String? {
        guard captureDate == nil, let photoKitDate else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: photoKitDate)
    }
    func sameOriginals(as other: UploadItem) -> Bool {
        guard site == other.site, ownerID == other.ownerID, mediaType == other.mediaType,
              !resources.isEmpty, resources.count == other.resources.count else { return false }
        return resources.allSatisfy { file in other.resources.contains {
            $0.role == file.role && $0.sha256 == file.sha256 && $0.size == file.size
        } }
    }
    mutating func skipDuplicate(of originalID: UUID) {
        phase = .skipped
        duplicate = true
        duplicateSource = .localTask(originalID)
        message = "相同原件已在本机上传队列中，本次已跳过。"
    }
    func originalTask(in tasks: [UUID: UploadItem]) -> UploadItem {
        var original = self
        while case .localTask(let id) = original.duplicateSource, let task = tasks[id] {
            original = task
        }
        return original
    }
    func body() throws -> Data {
        guard resources.count == (mediaType == "live_photo" ? 2 : 1),
              Set(resources.map(\.role)) == Set(mediaType == "live_photo" ? ["original", "live_video"] : ["original"]) else {
            throw UploadFailure(message: "原始资源不完整，不能创建上传。")
        }
        var json = (try JSONSerialization.jsonObject(with: fields)) as? [String: Any] ?? [:]
        json["media_type"] = mediaType
        json["files"] = resources.map(\.specification)
        json["child_ids"] = childIDs
        json["batch_name"] = batchName
        if let notificationBatch {
            json["upload_batch"] = ["id": notificationBatch.id.uuidString.lowercased(), "size": notificationBatch.size]
        }
        if let replacePendingMediaID { json["replace_pending_media_id"] = replacePendingMediaID }
        json["timeline_date"] = archiveDate as Any? ?? NSNull()
        if let permissions {
            json["share_allowed"] = !permissions.adminsOnly
            json["link_share_allowed"] = permissions.linkSharingAllowed
        }
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
}

struct ByteProgress: Equatable {
    let processed: Int64
    let total: Int64?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(processed) / Double(total))
    }

    var byteCountText: String {
        let sent = ByteCountFormatter.string(fromByteCount: processed, countStyle: .file)
        guard let total else { return "\(sent) · 总大小待确认" }
        return "\(sent) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }

    var percentageText: String? {
        fraction?.formatted(.percent.precision(.fractionLength(0...1)))
    }

    func remainingTime(bytesPerSecond: Double) -> Double? {
        guard let total, bytesPerSecond.isFinite, bytesPerSecond > 0, processed < total else { return nil }
        return Double(total - processed) / bytesPerSecond
    }

    static func remainingTimeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "估算中" }
        if seconds >= 86_400 { return "超过 1 天" }
        let minutes = Int((seconds / 60).rounded(.up))
        if seconds <= 59 { return "\(max(1, Int(seconds.rounded(.up)))) 秒" }
        if minutes < 60 { return "\(minutes) 分钟" }
        if minutes == 60 { return "1 小时" }
        return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }
}

struct UploadTiming {
    private static let window: Duration = .seconds(3)
    private var startedAt: ContinuousClock.Instant?
    private var transferStartedAt: ContinuousClock.Instant?
    private var transferred: Duration = .zero
    private var sampledAt: Duration = .zero
    private var samples: [(start: Duration, end: Duration, bytes: Int64)] = []
    private var verificationSeconds: Double = 0
    private var verifications = 0

    mutating func begin(at now: ContinuousClock.Instant = .now) {
        if startedAt == nil { startedAt = now }
    }

    mutating func setTransferring(_ transferring: Bool, at now: ContinuousClock.Instant = .now) {
        guard startedAt != nil else { return }
        if transferring, transferStartedAt == nil {
            transferStartedAt = now
            sampledAt = transferred
        } else if !transferring, let transferStartedAt {
            transferred += transferStartedAt.duration(to: now)
            self.transferStartedAt = nil
        }
    }

    private func transferTime(at now: ContinuousClock.Instant) -> Duration {
        transferred + (transferStartedAt?.duration(to: now) ?? .zero)
    }

    mutating func record(_ bytes: Int64, at now: ContinuousClock.Instant = .now) {
        guard bytes > 0 else { return }
        let end = transferTime(at: now)
        samples.removeAll { $0.end <= end - Self.window }
        samples.append((sampledAt, end, bytes))
        sampledAt = end
    }

    func bytesPerSecond(at now: ContinuousClock.Instant = .now) -> Double? {
        let end = transferTime(at: now)
        let duration = min(end, Self.window)
        guard duration >= .seconds(1) else { return nil }
        let cutoff = end - duration
        let bytes = samples.lazy.filter { $0.end > cutoff }.reduce(0.0) { bytes, sample in
            guard sample.start < cutoff else { return bytes + Double(sample.bytes) }
            let fraction = (sample.end - cutoff) / (sample.end - sample.start)
            return bytes + Double(sample.bytes) * fraction
        }
        guard bytes > 0 else { return nil }
        return bytes / (duration / .seconds(1))
    }

    func remainingTime(bytes: Int64, at now: ContinuousClock.Instant) -> Double? {
        guard let startedAt, let rate = bytesPerSecond(at: now) else { return nil }
        // Scale the latest transfer rate by the batch's observed time in all upload stages.
        // The transfer clock advances once even when several PUTs overlap.
        return Double(bytes) / rate * (startedAt.duration(to: now) / transferTime(at: now))
    }

    mutating func recordVerification(since start: ContinuousClock.Instant, at now: ContinuousClock.Instant = .now) {
        verificationSeconds += start.duration(to: now) / .seconds(1)
        verifications += 1
    }

    func remainingVerificationTime(since start: ContinuousClock.Instant, at now: ContinuousClock.Instant) -> Double? {
        guard verifications > 0 else { return nil }
        let remaining = verificationSeconds / Double(verifications) - start.duration(to: now) / .seconds(1)
        return remaining > 0 ? remaining : nil
    }
}

struct UploadStore {
    private final class OriginalWriteBudget: @unchecked Sendable {
        let lock = NSLock()
        var remaining: Int64 = 0
    }

    let directory: URL
    private let originalWriteBudget = OriginalWriteBudget()
    var manifest: URL { directory.appendingPathComponent("queue.json") }
    static let cacheLimit: Int64 = 8 * 1024 * 1024 * 1024
    static let freeReserve: Int64 = 512 * 1024 * 1024

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var root = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        #endif
    }
    func load(resumeActiveWork: Bool = false) throws -> [UploadItem] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        var items = try JSONDecoder().decode([UploadItem].self, from: Data(contentsOf: manifest))
        for i in items.indices where items[i].phase.canPause {
            if resumeActiveWork, items[i].confirmed, items[i].phase == .queued || items[i].phase == .uploading {
                items[i].phase = .queued
                if items[i].retry == nil { items[i].message = "等待续传，将核对服务端分片。" }
            } else if resumeActiveWork, items[i].phase.needsPreparation {
                if items[i].phase == .preparing { items[i].phase = .selected }
                items[i].message = items[i].phase == .waitingForICloud ? "" : "等待重新读取原件。"
            } else {
                items[i].phase = .paused
                items[i].message = "已恢复本机记录；继续时将核对服务端分片。"
            }
        }
        return items
    }
    func save(_ items: [UploadItem]) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: manifest, options: .atomic)
    }
    func itemDirectory(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    func file(_ resource: UploadResource, itemID: UUID) throws -> URL {
        guard resource.path == URL(fileURLWithPath: resource.path).lastPathComponent,
              !resource.path.isEmpty, resource.path != ".", resource.path != ".." else {
            throw UploadFailure(message: "缓存路径不合法。")
        }
        return itemDirectory(itemID).appendingPathComponent(resource.path)
    }
    func removeFiles(_ id: UUID) throws {
        let url = itemDirectory(id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    func cacheBytes() throws -> Int64 {
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in entries {
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A completed upload can remove its cached originals during this scan.
                continue
            }
        }
        return total
    }
    func checkSpace() throws {
        guard try availableOriginalBytes() > 0 else { throw OriginalSpaceRequired(bytes: 1) }
    }

    func beginOriginalWrite(minimumBytes: Int64 = 1) throws {
        try originalWriteBudget.lock.withLock {
            originalWriteBudget.remaining = try availableOriginalBytes()
            guard originalWriteBudget.remaining >= minimumBytes else {
                throw OriginalSpaceRequired(bytes: minimumBytes)
            }
        }
    }

    func writeOriginal(_ data: Data, to file: FileHandle) throws {
        try originalWriteBudget.lock.withLock {
            let size = Int64(data.count)
            if size > originalWriteBudget.remaining {
                // Completed uploads may have released cache space since the last write.
                originalWriteBudget.remaining = try availableOriginalBytes()
            }
            guard size <= originalWriteBudget.remaining else {
                throw OriginalSpaceRequired(bytes: size)
            }
            originalWriteBudget.remaining -= size
            do { try file.write(contentsOf: data) }
            catch {
                let failure = error as NSError
                if (failure.domain == NSCocoaErrorDomain && failure.code == CocoaError.fileWriteOutOfSpace.rawValue) ||
                    (failure.domain == NSPOSIXErrorDomain && failure.code == Int(POSIXErrorCode.ENOSPC.rawValue)) {
                    throw OriginalSpaceRequired(bytes: size)
                }
                throw error
            }
        }
    }

    func availableOriginalBytes() throws -> Int64 {
        let free = try FileManager.default.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber
        return max(0, min(Self.cacheLimit - (try cacheBytes()), (free?.int64Value ?? 0) - Self.freeReserve))
    }
}

enum FileIntegrity {
    static let blockSize = 4 * 1024 * 1024
    // CRC64/XZ (reflected ECMA polynomial, init/xorout all ones), identical to hash-wasm and COS.
    private static let table: [UInt64] = (0..<256).map { index in
        var crc = UInt64(index)
        for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xC96C5795D7870F42 : 0) }
        return crc
    }
    struct Digest: Equatable { let size: Int64; let sha256: String; let crc64: String }
    static func fingerprint(_ url: URL, bytesRead: (Int64) -> Void = { _ in },
                            check: () throws -> Void = {}) throws -> Digest {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256(), crc = UInt64.max, size: Int64 = 0
        while true {
            try check()
            // FileHandle bridges NSData. Drain each block's autoreleases, including in a
            // detached task without a UIKit run loop, so a 1 GiB file stays bounded.
            let hasData = try autoreleasepool {
                guard let data = try handle.read(upToCount: blockSize), !data.isEmpty else { return false }
                sha.update(data: data)
                for byte in data { crc = table[Int((crc ^ UInt64(byte)) & 255)] ^ (crc >> 8) }
                size += Int64(data.count)
                return true
            }
            if !hasData { break }
            bytesRead(size)
        }
        guard size > 0 else { throw UploadFailure(message: "原始文件为空。") }
        return Digest(size: size, sha256: sha.finalize().map { String(format: "%02x", $0) }.joined(), crc64: String(crc ^ UInt64.max))
    }
    static func block(_ url: URL, offset: Int64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw UploadFailure(message: "本机原件缓存不完整；请重新提取原件。")
        }
        return data
    }
}

// Select matching generations. Never mix an original photo with an edited paired video.
enum PhotoResourcePolicy {
    struct Choice: Equatable { let types: [Int]; let edited: Bool }
    static func select(types: [Int], live: Bool, video: Bool) throws -> Choice {
        let available = Set(types)
        let original = live ? [1, 9] : video ? [2] : [1]
        if Set(original).isSubset(of: available) { return Choice(types: original, edited: false) }
        let rendered = live ? [5, 10] : video ? [6] : [5]
        if Set(rendered).isSubset(of: available) { return Choice(types: rendered, edited: true) }
        throw UploadFailure(message: live ? "Live Photo 缺少同一版本的静态图或配对 MOV，未按普通照片导入。" : "没有可读取的原始或完整尺寸资源。")
    }
}

@MainActor protocol UploadService {
    func create(body: Data, key: UUID, withPermissions: Bool) async throws -> UploadCreation
    func status(_ task: RemoteUpload) async throws -> RemoteStatus
    func sign(_ task: RemoteUpload, number: Int) async throws -> SignedUpload
    func put(_ file: URL, offset: Int64, length: Int64, to signed: SignedUpload,
             progress: @escaping @MainActor (Int64?) -> Void) async throws
    func complete(_ task: RemoteUpload) async throws
}

enum UploadActivity: String, CaseIterable {
    case checkingOriginal = "正在校验本机原件"
    case creatingUpload = "正在创建上传任务"
    case checkingUpload = "正在核对上传状态"
    case checkingParts = "正在核对已传分片"
    case preparingPart = "正在准备文件分片"
    case requestingPartURL = "正在获取分片上传地址"
    case transferring = "正在上传"
    case confirmingPart = "等待服务器确认分片"
    case verifyingFile = "等待服务器校验原件"
    case retrying = "等待重试"
}

@MainActor enum MultipartUploader {
    static func uploadAvatar(_ jpeg: Data, key: UUID, service: UploadService,
                             progress: (Double) -> Void) async throws -> Int {
        guard !jpeg.isEmpty, jpeg.count <= 1024 * 1024 else {
            throw UploadFailure(message: "头像图片须小于或等于 1 MB。")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("yearly-avatar-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        #if os(iOS)
        try jpeg.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try jpeg.write(to: file, options: .atomic)
        #endif
        let digest = try await Task.detached(priority: .utility) { try FileIntegrity.fingerprint(file) }.value
        var resource = UploadResource(role: "original", filename: "avatar.jpg", mimeType: "image/jpeg",
                                      path: file.path, size: digest.size, sha256: digest.sha256, crc64: digest.crc64)
        let body = try JSONSerialization.data(withJSONObject: [
            "purpose": "avatar", "media_type": "photo", "files": [resource.specification],
        ])
        let result = try await retry { try await service.create(body: body, key: key, withPermissions: false) }
        guard result.media_id > 0 else { throw UploadFailure(message: "未获得有效的头像记录。") }
        if result.duplicate == true && result.tasks.isEmpty {
            progress(1)
            return result.media_id
        }
        guard result.tasks.count == 1, let task = result.tasks.first, task.media_id == result.media_id else {
            throw UploadFailure(message: "头像上传任务不匹配，未更改资料。")
        }
        resource.task = task
        try await upload(resource, file: file, service: service) { bytes, complete in
            progress(complete ? 1 : min(0.95, Double(bytes) / Double(resource.size)))
        }
        return result.media_id
    }

    static func retry<T>(sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
                         onRetry: () -> Void = {},
                         operation: () async throws -> T) async throws -> T {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do { return try await operation() }
            catch {
                if error is CancellationError { throw error }
                let partError = error as? UploadHTTPError
                let refreshSignature = partError.map { $0.isCloudPart && [403, 409].contains($0.status) } ?? false
                let retryable = UploadRetry.isTransient(error) || refreshSignature
                guard retryable && attempt < 2 else { throw error }
                onRetry()
                let delay = max(Double(1 << attempt), min(60, partError?.retryAfter ?? 0))
                try await sleep(UInt64(delay * 1_000_000_000))
            }
        }
        throw UploadFailure(message: "重试次数已用完。")
    }
    static func upload(_ resource: UploadResource, file: URL, service: UploadService,
                       concurrentParts: Int = 1, progress: @escaping @MainActor (Int64, Int64) -> Void = { _, _ in },
                       activity: @escaping @MainActor (Set<UploadActivity>) -> Void = { _ in },
                       checkpoint: (Int64, Bool) throws -> Void) async throws {
        guard let task = resource.task,
              task.sha256 == resource.sha256, task.file_size == resource.size, task.file_role == resource.role,
              (0...(128 * 1024 * 1024)).contains(task.part_size) else {
            throw UploadFailure(message: "服务端任务与本机原件不匹配。")
        }
        let direct = task.part_size == 0
        let status = try await retry(onRetry: { activity([.retrying]) }) {
            activity([direct ? .checkingUpload : .checkingParts])
            return try await service.status(task)
        }
        if status.status == "complete" { try checkpoint(resource.size, true); return }
        guard ["pending", "uploading"].contains(status.status) else { throw UploadFailure(message: "任务当前不可续传。") }
        if direct {
            if status.uploaded != true {
                try await retry(onRetry: { activity([.retrying]) }) {
                    activity([.transferring])
                    let signed = try await service.sign(task, number: 1)
                    var previous: Int64 = 0
                    do {
                        try await service.put(file, offset: 0, length: resource.size, to: signed) { bytes in
                            if let bytes, bytes > 0 && bytes < previous { return }
                            progress(bytes ?? 0, max(0, (bytes ?? 0) - previous))
                            previous = bytes ?? 0
                        }
                    } catch let error as UploadHTTPError where error.isCloudPart && error.status == 409 {
                        // The upload may have succeeded before a response was lost. Verify the object below.
                    }
                }
            }
            try checkpoint(resource.size, false)
            progress(0, 0)
            try await retry(onRetry: { activity([.retrying]) }) {
                activity([.verifyingFile])
                try await service.complete(task)
            }
            try checkpoint(resource.size, true)
            return
        }
        let size = Int64(task.part_size)
        let count = Int((resource.size + size - 1) / size)
        guard count <= 10000 else { throw UploadFailure(message: "分片数超出协议限制。") }
        var uploaded = Set<Int>(), completed: Int64 = 0
        for part in status.parts {
            guard (1...count).contains(part.number), uploaded.insert(part.number).inserted,
                  part.size == min(size, resource.size - Int64(part.number - 1) * size) else {
                throw UploadFailure(message: "服务端分片大小或序号异常，未继续上传。")
            }
            completed += part.size
        }
        try checkpoint(completed, false)
        var inFlight: [Int: Int64] = [:]
        var partActivities: [Int: UploadActivity] = [:]
        @MainActor func updatePart(_ number: Int, _ stage: UploadActivity?) {
            guard partActivities[number] != stage else { return }
            partActivities[number] = stage
            if !partActivities.isEmpty { activity(Set(partActivities.values)) }
        }
        @MainActor func sendPart(_ number: Int) async throws -> (Int, Int64) {
            try Task.checkCancellation()
            let offset = Int64(number - 1) * size
            let length = min(size, resource.size - offset)
            try await retry(onRetry: { updatePart(number, .retrying) }) {
                updatePart(number, .requestingPartURL)
                let signed = try await service.sign(task, number: number)
                updatePart(number, .preparingPart)
                try await service.put(file, offset: offset, length: length, to: signed) { bytes in
                    let previous = inFlight[number] ?? 0
                    if let bytes, bytes > 0 && bytes < previous { return }
                    inFlight[number] = bytes
                    progress(inFlight.values.reduce(0, +), max(0, (bytes ?? 0) - previous))
                    let stage: UploadActivity = bytes.map { $0 == length ? .confirmingPart : .transferring } ?? .preparingPart
                    updatePart(number, stage)
                }
            }
            return (number, length)
        }

        let pending = (1...count).filter { !uploaded.contains($0) }
        try await withThrowingTaskGroup(of: (Int, Int64).self) { group in
            var numbers = pending.makeIterator()
            for _ in 0..<concurrentParts {
                guard let number = numbers.next() else { break }
                group.addTask { try await sendPart(number) }
            }
            while let (number, length) = try await group.next() {
                try Task.checkCancellation()
                updatePart(number, nil)
                inFlight[number] = nil
                completed += length
                try checkpoint(completed, false)
                progress(inFlight.values.reduce(0, +), 0)
                if let next = numbers.next() {
                    group.addTask { try await sendPart(next) }
                }
            }
        }
        try Task.checkCancellation()
        try await retry(onRetry: { activity([.retrying]) }) {
            activity([.verifyingFile])
            try await service.complete(task)
        }
        try checkpoint(resource.size, true)
    }
}
