import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

@MainActor final class MockUploadService: UploadService {
    var remoteParts: [Int: Data] = [:]
    var signed: [Int] = []
    var putCount = 0
    var completed = false
    var completionError: Error?
    var putErrors: [Error] = []
    var largestBlock = 0
    var beforeAcknowledging: ((Int, @MainActor (Int64?) -> Void) async throws -> Void)?
    var expectedSize: Int64 = 0
    var discardBytes = false
    var knownParts: [RemotePart]?
    var createUpload: ((Data, UUID) throws -> UploadCreation)?
    func create(body: Data, key: UUID, withPermissions: Bool) async throws -> UploadCreation {
        guard let createUpload else { fatalError("unexpected upload creation") }
        return try createUpload(body, key)
    }
    func status(_ task: RemoteUpload) async throws -> RemoteStatus {
        RemoteStatus(status: completed ? "complete" : "uploading", parts: knownParts ?? remoteParts.sorted { $0.key < $1.key }.map { RemotePart(number: $0.key, size: Int64($0.value.count)) })
    }
    func sign(_ task: RemoteUpload, number: Int) async throws -> SignedUpload {
        signed.append(number)
        return SignedUpload(url: URL(string: "https://cos.invalid/part?number=\(number)&generation=\(signed.count)")!,
                            headers: [:])
    }
    func put(_ file: URL, offset: Int64, length: Int64, to signed: SignedUpload,
             progress: @escaping @MainActor (Int64?) -> Void) async throws {
        let data = try FileIntegrity.block(file, offset: offset, count: Int(length))
        putCount += 1
        largestBlock = max(largestBlock, data.count)
        if !putErrors.isEmpty { throw putErrors.removeFirst() }
        let query = URLComponents(url: signed.url, resolvingAgainstBaseURL: false)!.queryItems!
        let number = Int(query.first { $0.name == "number" }!.value!)!
        progress(0)
        try await beforeAcknowledging?(number, progress)
        progress(Int64(data.count))
        if !discardBytes { remoteParts[number] = data }
        expectedSize += Int64(data.count)
    }
    func complete(_ task: RemoteUpload) async throws {
        if let completionError { throw completionError }
        completed = true
    }
}

@main struct UploadTests {
    @MainActor static var assertions = 0
    @MainActor static func expect(_ condition: Bool, _ label: String) {
        assertions += 1
        guard condition else { fatalError("FAILED: \(label)") }
    }
    @MainActor static func rejects(_ label: String, operation: () async throws -> Void) async {
        do { try await operation(); fatalError("FAILED (did not reject): \(label)") }
        catch { assertions += 1 }
    }
    static func resource(_ url: URL, role: String = "original", partSize: Int = FileIntegrity.blockSize) throws -> UploadResource {
        let hash = try FileIntegrity.fingerprint(url)
        return UploadResource(role: role, filename: "SYNTHETIC.HEIC", mimeType: "image/heic", path: url.lastPathComponent,
                              size: hash.size, sha256: hash.sha256, crc64: hash.crc64,
                              task: RemoteUpload(id: UUID().uuidString, media_id: 1, sha256: hash.sha256, file_size: hash.size, file_role: role, part_size: partSize, status: "pending"))
    }
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Yearly-synthetic-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vector = root.appendingPathComponent("vector")
        try Data("123456789".utf8).write(to: vector)
        let digest = try FileIntegrity.fingerprint(vector)
        expect(digest.crc64 == "11051210869376104954", "CRC64/XZ independent check vector")
        expect(digest.sha256 == "15e2b0d3c33891ebb0f1ef609ec419420c20e320ce94c65fbc8c3312448eb225", "SHA-256 check vector")
        let direct = MockUploadService()
        let directResource = try resource(vector, partSize: 0)
        var directStages: [Set<UploadActivity>] = []
        try await MultipartUploader.upload(directResource, file: vector, service: direct,
                                           activity: { directStages.append($0) }) { _, _ in }
        expect(direct.putCount == 1 && direct.completed, "direct upload uses one PUT and verifies the file")
        expect(directStages == [[.checkingUpload], [.transferring], [.verifyingFile]], "direct progress has no multipart stage")
        let blocks = root.appendingPathComponent("hash-progress")
        try Data(repeating: 0x5a, count: FileIntegrity.blockSize + 11).write(to: blocks)
        var bytesRead: [Int64] = []
        let measured = try FileIntegrity.fingerprint(blocks, bytesRead: { bytesRead.append($0) })
        expect(bytesRead == [Int64(FileIntegrity.blockSize), measured.size], "integrity progress reports only bytes actually read")
        expect(try PhotoResourcePolicy.select(types: [5, 10, 1, 9], live: true, video: false) == .init(types: [1, 9], edited: false), "prefer unmodified Live Photo pair")
        expect(try PhotoResourcePolicy.select(types: [5, 10], live: true, video: false) == .init(types: [5, 10], edited: true), "label edited pair")
        expect(try PhotoResourcePolicy.select(types: [1, 5], live: false, video: false).types == [1], "ordinary HEIC original")
        await rejects("do not mix original and edited pair") { _ = try PhotoResourcePolicy.select(types: [1, 10], live: true, video: false) }
        await rejects("missing MOV must not become photo") { _ = try PhotoResourcePolicy.select(types: [1], live: true, video: false) }
        expect(OriginalMetadata.wallTime("2020:02:03 04:05:06") == "2020-02-03T04:05:06", "EXIF local time remains local")
        expect(OriginalMetadata.wallTime("2020-02-30T04:05:06") == nil, "invalid calendar date")
        expect(OriginalMetadata.offset("2020-01-01T12:00:00+08:00") == 480, "explicit QuickTime offset")
        expect(OriginalMetadata.offset("2020:01:01 12:00:00") == nil, "do not invent timezone")
        expect(OriginalMetadata.fields([:])["original_taken_at_local"] == nil, "do not use import time")
        expect(OriginalMetadata.fields(["DateTimeOriginal": "2020:01:02 03:04:05", "com.apple.quicktime.creationdate": "2020-01-02T03:04:05Z"])["original_offset_minutes"] == nil, "do not borrow mismatched timezone")
        var coordinates: [String: Any] = ["latitude": 30.0]
        OriginalMetadata.fillCoordinates(&coordinates, fallbacks: [
            ["latitude": 91.0, "longitude": 80.0], ["latitude": 39.8812, "longitude": 116.4074, "altitude": Double.nan]
        ])
        expect(coordinates["latitude"] as? Double == 39.8812 && coordinates["longitude"] as? Double == 116.4074,
               "use a complete validated pair from the same recorded source")
        expect(coordinates["altitude"] == nil, "omit non-finite fallback altitude")
        OriginalMetadata.fillCoordinates(&coordinates, fallbacks: [["latitude": 32.0, "longitude": 120.0]])
        expect(coordinates["latitude"] as? Double == 39.8812, "keep a valid original coordinate pair")

        // Actual synthetic HEIC, with EXIF/GPS. No private photo input or network.
        let heic = root.appendingPathComponent("synthetic.heic")
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let destination = CGImageDestinationCreateWithURL(heic as CFURL, UTType.heic.identifier as CFString, 1, nil)!
        let properties: [String: Any] = [kCGImagePropertyExifDictionary as String: ["DateTimeOriginal": "2020:01:02 03:04:05", "OffsetTimeOriginal": "+08:00", "ExposureTime": 0.01, "FNumber": 2.0], kCGImagePropertyGPSDictionary as String: ["Latitude": 30.0, "LatitudeRef": "N", "Longitude": 120.0, "LongitudeRef": "E"]]
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        expect(CGImageDestinationFinalize(destination), "create synthetic HEIC")
        let before = try FileIntegrity.fingerprint(heic)
        let metadata = try OriginalMetadata.image(heic)
        expect(metadata["DateTimeOriginal"] as? String == "2020:01:02 03:04:05", "read HEIC EXIF")
        expect(metadata["latitude"] as? Double == 30, "read HEIC GPS")
        expect(try FileIntegrity.fingerprint(heic) == before, "metadata read preserves every byte")
        let mock = MockUploadService()
        let heicResource = try resource(heic)
        var success = false
        try await MultipartUploader.upload(heicResource, file: heic, service: mock) { _, complete in success = complete }
        expect(success && mock.completed, "HEIC completes after server confirmation")
        expect(mock.remoteParts[1] == (try Data(contentsOf: heic)), "HEIC uploaded without conversion")

        let avatarFile = root.appendingPathComponent("avatar.jpg")
        let avatarDestination = CGImageDestinationCreateWithURL(avatarFile as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(avatarDestination, context.makeImage()!, nil)
        expect(CGImageDestinationFinalize(avatarDestination), "create synthetic avatar JPEG")
        let avatar = try Data(contentsOf: avatarFile)
        let avatarDigest = try FileIntegrity.fingerprint(avatarFile)
        let avatarService = MockUploadService()
        let avatarKey = UUID()
        avatarService.createUpload = { body, key in
            let fields = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            let files = fields?["files"] as? [[String: Any]]
            expect(fields?["purpose"] as? String == "avatar" && fields?["media_type"] as? String == "photo", "avatar uses the dedicated media purpose")
            expect(key == avatarKey && files?.count == 1, "avatar retries keep the same idempotency key")
            expect(files?.first?["sha256"] as? String == avatarDigest.sha256 &&
                   files?.first?["crc64"] as? String == avatarDigest.crc64, "avatar integrity is checked")
            return UploadCreation(media_id: 8, tasks: [
                RemoteUpload(id: "avatar-mock", media_id: 8, sha256: avatarDigest.sha256, file_size: avatarDigest.size,
                             file_role: "original", part_size: FileIntegrity.blockSize, status: "pending"),
            ], duplicate: false)
        }
        avatarService.completionError = UploadHTTPError(status: 409, isCloudPart: false)
        var avatarProgress = [Double]()
        await rejects("avatar must not attach before verification") {
            _ = try await MultipartUploader.uploadAvatar(avatar, key: avatarKey, service: avatarService) { avatarProgress.append($0) }
        }
        expect(!avatarProgress.contains(1), "avatar progress stays below complete after failed verification")
        avatarService.completionError = nil
        let avatarID = try await MultipartUploader.uploadAvatar(avatar, key: avatarKey, service: avatarService) { avatarProgress.append($0) }
        expect(avatarID == 8 && avatarProgress.last == 1 && avatarService.putCount == 1 && avatarService.remoteParts[1] == avatar,
               "avatar retry resumes and attaches only verified bytes")
        let alreadyUploaded = MockUploadService()
        alreadyUploaded.createUpload = { _, _ in UploadCreation(media_id: 8, tasks: [], duplicate: true) }
        let duplicateID = try await MultipartUploader.uploadAvatar(avatar, key: UUID(), service: alreadyUploaded) { _ in }
        expect(duplicateID == 8 && alreadyUploaded.putCount == 0, "duplicate avatar reuses existing data")

        let multi = root.appendingPathComponent("multipart.mov")
        let data = Data(repeating: 0xA5, count: FileIntegrity.blockSize * 2 + 17)
        try data.write(to: multi)
        let multipart = try resource(multi)
        let resumed = MockUploadService()
        resumed.remoteParts[1] = data.prefix(FileIntegrity.blockSize)
        // Expired signed URL and transient COS conflict: get a new signature each time.
        resumed.putErrors = [UploadHTTPError(status: 403, isCloudPart: true), UploadHTTPError(status: 409, isCloudPart: true)]
        var events: [Set<UploadActivity>] = []
        try await MultipartUploader.upload(multipart, file: multi, service: resumed, activity: { events.append($0) }) { _, _ in }
        expect(events.first == [.checkingParts] && events.last == [.verifyingFile], "resume checks remote parts before verifying the file")
        expect(events.filter { $0 == [.retrying] }.count == 2, "each retry reports the backoff before requesting a fresh URL")
        expect(resumed.signed == [2, 2, 2, 3], "skip existing part and refresh expired signatures")
        expect(resumed.largestBlock == FileIntegrity.blockSize, "bounded multipart memory")
        expect(resumed.remoteParts.sorted { $0.key < $1.key }.reduce(Data()) { $0 + $1.value } == data, "resumed bytes exact")
        let parallel = MockUploadService()
        var activeParts = Set<Int>(), peak = 0, confirmed: Int64 = 0, pendingBytes: Int64 = 0
        events.removeAll()
        parallel.beforeAcknowledging = { number, report in
            activeParts.insert(number)
            peak = max(peak, activeParts.count)
            defer { activeParts.remove(number) }
            if number == 1 {
                report(Int64(FileIntegrity.blockSize))
                // Keep the first PUT outstanding until the other lane has uploaded the rest.
                for _ in 0..<500 where parallel.remoteParts[3] == nil {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                expect(parallel.remoteParts[3] != nil && !parallel.completed, "later part acknowledged before first")
            } else {
                for _ in 0..<500 where !events.contains(where: { $0.contains(.confirmingPart) }) {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                report(3)
            }
        }
        try await MultipartUploader.upload(multipart, file: multi, service: parallel, concurrentParts: 2, progress: { bytes, _ in
            pendingBytes = bytes
            expect(confirmed + bytes <= multipart.size, "confirmed and in-flight bytes cannot overlap")
        }, activity: { events.append($0) }) { bytes, _ in confirmed = bytes }
        expect(events.contains([.transferring, .confirmingPart]), "a part can be transferring while another awaits its HTTP response")
        expect(events.contains { $0.contains(.preparingPart) } && events.contains { $0.contains(.requestingPartURL) },
               "part preparation and URL requests are observable")
        expect(events.last == [.verifyingFile], "whole-file verification replaces part activity after all acknowledgements")
        expect(peak == 2 && pendingBytes == 0 && confirmed == multipart.size, "bounded parallel progress")
        expect(parallel.completed && parallel.remoteParts.count == 3, "all parts verified before completion")
        let configured = MockUploadService()
        try await MultipartUploader.upload(resource(multi, partSize: 16 * 1024 * 1024), file: multi, service: configured) { _, _ in }
        expect(configured.signed == [1] && configured.largestBlock == data.count, "honor server 16 MiB part size instead of hardcoding 4 MiB")
        let failed = MockUploadService()
        failed.completionError = UploadHTTPError(status: 409, isCloudPart: false)
        var reportedComplete = false
        await rejects("HEAD integrity 409 must not succeed") {
            try await MultipartUploader.upload(heicResource, file: heic, service: failed) { _, complete in reportedComplete = complete }
        }
        expect(!reportedComplete, "no success before integrity verification")
        var unverified = UploadItem(assetIdentifier: "synthetic", site: "https://yearly.invalid/", ownerID: 1, name: "pending", mediaType: "photo")
        unverified.resources = [heicResource]
        unverified.resources[0].uploadedBytes = heicResource.size
        unverified.phase = .uploading
        let sent = ByteProgress(processed: unverified.uploadedBytes, total: unverified.size)
        expect(sent.fraction == 1 && unverified.phase != .complete, "all bytes sent does not imply verification")
        let mixed = ByteProgress(processed: 4, total: 4 + 396)
        expect(mixed.fraction == 0.01, "a small photo and a large video are weighted by bytes")
        expect(mixed.remainingTime(bytesPerSecond: 8) == 49.5, "ETA uses remaining bytes")
        let unknown = ByteProgress(processed: 4, total: nil)
        expect(unknown.fraction == nil && unknown.remainingTime(bytesPerSecond: 8) == nil, "unknown original size never becomes a fabricated percent")
        var timing = UploadTiming()
        let start = ContinuousClock.now
        timing.begin(at: start)
        timing.setTransferring(true, at: start + .seconds(3))
        timing.record(300, at: start + .milliseconds(3500))
        expect(timing.bytesPerSecond(at: start + .milliseconds(3500)) == nil, "wait for a measured second of actual transfer")
        timing.record(900, at: start + .seconds(4))
        timing.setTransferring(false, at: start + .seconds(4))
        expect(timing.bytesPerSecond(at: start + .seconds(6)) == 1200, "preparation and confirmation do not lower the network speed")
        expect(timing.remainingTime(bytes: 1200, at: start + .seconds(6)) == 6, "ETA includes time spent outside the transfer")
        timing.setTransferring(true, at: start + .seconds(6))
        timing.setTransferring(true, at: start + .milliseconds(6500))
        timing.record(600, at: start + .seconds(7))
        expect(timing.bytesPerSecond(at: start + .seconds(7)) == 900, "retain the rate across parts and count overlapping transfers once")
        timing.record(120, at: start + .seconds(9))
        expect(timing.bytesPerSecond(at: start + .seconds(9)) == 240, "use the latest three seconds of transfer")
        expect(timing.bytesPerSecond(at: start + .milliseconds(9500)) == 140, "include only the portion of a sample inside the window")
        expect(timing.bytesPerSecond(at: start + .seconds(12)) == nil, "a stalled PUT loses its stale rate")
        expect(timing.remainingVerificationTime(since: start, at: start) == nil, "no completion estimate before a verification has been measured")
        timing.recordVerification(since: start, at: start + .seconds(2))
        timing.recordVerification(since: start, at: start + .seconds(4))
        expect(timing.remainingVerificationTime(since: start, at: start + .seconds(1)) == 2, "estimate the final wait after all bytes are sent")
        expect(timing.remainingVerificationTime(since: start, at: start + .seconds(4)) == nil, "a longer verification shows the current stage")
        let invalidParts = MockUploadService()
        invalidParts.knownParts = [RemotePart(number: 1, size: 1)]
        await rejects("malformed resume part") { try await MultipartUploader.upload(multipart, file: multi, service: invalidParts) { _, _ in } }
        let cancelled = Task { @MainActor in
            try Task.checkCancellation()
            try await MultipartUploader.upload(multipart, file: multi, service: MockUploadService()) { _, _ in }
        }
        cancelled.cancel()
        await rejects("cancellation") { try await cancelled.value }
        var retries = 0, delays: [UInt64] = []
        await rejects("network retry bounded") {
            let _: Int = try await MultipartUploader.retry(sleep: { delays.append($0) }) {
                retries += 1; throw URLError(.notConnectedToInternet)
            }
        }
        expect(retries == 3 && delays == [1_000_000_000, 2_000_000_000], "three attempts exponential backoff")
        retries = 0
        await rejects("authentication failure never retried") {
            let _: Int = try await MultipartUploader.retry(sleep: { _ in }) { retries += 1; throw UploadHTTPError(status: 401, isCloudPart: false) }
        }
        expect(retries == 1, "unauthorized failure is immediate")

        let budgetStore = try UploadStore(directory: root.appendingPathComponent("cache-budget"))
        let previousOriginal = budgetStore.directory.appendingPathComponent("previous-original")
        try Data().write(to: previousOriginal)
        let previousFile = try FileHandle(forWritingTo: previousOriginal)
        try previousFile.truncate(atOffset: UInt64(UploadStore.cacheLimit - 8))
        try previousFile.close()
        let activeOriginals = try ["local", "icloud"].map { name in
            let url = budgetStore.directory.appendingPathComponent(name)
            try Data().write(to: url)
            return try FileHandle(forWritingTo: url)
        }
        defer { for file in activeOriginals { try? file.close() } }
        let cloudBudget = budgetStore
        try budgetStore.beginOriginalWrite()
        try cloudBudget.beginOriginalWrite()
        try budgetStore.writeOriginal(Data(repeating: 0, count: 6), to: activeOriginals[0])
        await rejects("local and iCloud originals share one cache limit") {
            try cloudBudget.writeOriginal(Data(repeating: 0, count: 6), to: activeOriginals[1])
        }
        try cloudBudget.writeOriginal(Data(repeating: 0, count: 2), to: activeOriginals[1])
        expect(try budgetStore.cacheBytes() == UploadStore.cacheLimit, "concurrent originals can fill but not exceed the cache")
        try FileManager.default.removeItem(at: previousOriginal)
        try cloudBudget.writeOriginal(Data(repeating: 0, count: 1), to: activeOriginals[1])
        expect(try budgetStore.cacheBytes() == 9, "an in-progress original can use space released by a completed upload")

        let store = try UploadStore(directory: root.appendingPathComponent("store"))
        var live = UploadItem(assetIdentifier: "synthetic", site: "https://yearly.invalid/", ownerID: 1, name: "Live", mediaType: "live_photo")
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        expect(live.albumArchiveDay(timeZone: shanghai) == nil, "missing album date remains unknown")
        live.photoKitDate = ISO8601DateFormatter().date(from: "2026-10-29T22:30:00Z")
        expect(live.albumArchiveDay(timeZone: shanghai) == "2026-10-30", "album archive day uses the local timezone")
        live.captureDate = "2026-10-28T10:00:00"
        expect(live.albumArchiveDay(timeZone: shanghai) == nil, "original capture date takes precedence")
        var still = heicResource
        still.complete = true
        live.resources = [still, try resource(multi, role: "live_video")]
        live.phase = .uploading
        live.confirmed = true
        live.requestStarted = true
        live.childIDs = [1, 2, 3]
        live.archiveDate = "2024-01-02"
        live.batchName = "相册 · 冬游"
        let defaultPayload = try JSONSerialization.jsonObject(with: live.body()) as! [String: Any]
        expect(defaultPayload["share_allowed"] == nil && defaultPayload["link_share_allowed"] == nil, "existing queued uploads keep their request body")
        expect(defaultPayload["upload_batch"] == nil, "a started upload retains its idempotent request")
        live.notificationBatch = UploadNotificationBatch(id: UUID(), size: 5)
        live.permissions = UploadPermissions(linkSharingAllowed: false, adminsOnly: true)
        try store.save([live])
        var duplicate = live
        duplicate.name = "renamed original"
        duplicate.resources.reverse()
        expect(live.sameOriginals(as: duplicate), "duplicate identity ignores name and resource order")
        duplicate.resources[0].sha256 = "different-motion"
        expect(!live.sameOriginals(as: duplicate), "different Live Photo motion is not the same original set")
        duplicate = live
        duplicate.resources.removeLast()
        expect(!live.sameOriginals(as: duplicate), "static-only copy is not a complete Live Photo duplicate")
        duplicate = live
        duplicate.phase = .skipped
        duplicate.duplicate = true
        try store.save([duplicate])
        expect(try store.load()[0].phase == .skipped && duplicate.isTerminal, "duplicate skip survives restart as terminal")
        try store.save([live])
        let recovered = try store.load()[0]
        expect(recovered.phase == .paused && recovered.id == live.id, "restart preserves stable create key and pauses")
        expect(recovered.resources[0].complete && !recovered.resources[1].complete, "restart preserves partial Live Photo completion")
        let payload = try JSONSerialization.jsonObject(with: recovered.body()) as! [String: Any]
        let batchInfo = payload["upload_batch"] as? [String: Any]
        expect(recovered.notificationBatch == live.notificationBatch &&
               batchInfo?["id"] as? String == live.notificationBatch?.id.uuidString.lowercased() &&
               batchInfo?["size"] as? Int == 5, "one confirmation survives restart with a stable id and logical item count")
        expect(payload["batch_name"] as? String == live.batchName &&
               UploadItem.commonBatchName(in: [live, recovered]) == live.batchName, "resume displays and submits the confirmed batch name")
        var anotherBatch = recovered
        anotherBatch.batchName = "另一批"
        expect(UploadItem.commonBatchName(in: [recovered, anotherBatch]) == nil, "mixed batches have no common name")
        anotherBatch.batchName = ""
        expect(UploadItem.commonBatchName(in: [recovered, anotherBatch]) == nil &&
               UploadItem.commonBatchName(in: [anotherBatch]) == nil, "an unnamed batch is never inferred from its neighbors")
        expect((payload["files"] as? [[String: Any]])?.count == 2, "one request contains both roles")
        expect(payload["child_ids"] as? [Int] == [1, 2, 3], "one association list for all people and pets")
        expect(payload["share_allowed"] as? Bool == false && payload["link_share_allowed"] as? Bool == false,
               "restart preserves both upload permissions in the creation request")
        live.resources.removeLast()
        await rejects("incomplete Live Photo creation") { _ = try live.body() }
        live.resources[0].path = "../secret"
        await rejects("path escape") { _ = try store.file(live.resources[0], itemID: live.id) }
        var batch: [UploadItem] = []
        for n in 0..<100 {
            let service = MockUploadService()
            try await MultipartUploader.upload(heicResource, file: heic, service: service) { _, _ in }
            var item = UploadItem(assetIdentifier: "synthetic-\(n)", site: "https://yearly.invalid/", ownerID: 1, name: "\(n)", mediaType: n % 2 == 0 ? "photo" : "live_photo")
            item.resources = n % 2 == 0 ? [heicResource] : [heicResource, try resource(vector, role: "live_video")]
            if item.mediaType == "live_photo" {
                try await MultipartUploader.upload(item.resources[1], file: vector, service: MockUploadService()) { _, _ in }
            }
            batch.append(item)
            expect(service.largestBlock <= FileIntegrity.blockSize, "100-item batch bounded buffer \(n)")
        }
        try store.save(batch)
        expect(try store.load().map(\.id) == batch.map(\.id), "100-item order survives relaunch")
        if CommandLine.arguments.contains("--large") {
            let large = root.appendingPathComponent("synthetic-1GiB.mov")
            FileManager.default.createFile(atPath: large.path, contents: nil)
            let handle = try FileHandle(forWritingTo: large)
            try handle.truncate(atOffset: 1_073_741_824)
            try handle.close()
            let original = try resource(large)
            expect(original.size == 1_073_741_824, "1 GiB streaming fingerprint")
            // Independently checked with Python hashlib and oss2.utils.Crc64 on 256 zero blocks.
            expect(original.sha256 == "49bc20df15e412a64472421e13fe86ff1c5165e18b2afccf160d4dc19fe68a14", "1 GiB independent SHA reference")
            expect(original.crc64 == "3534425600523290380", "1 GiB independent CRC64/XZ reference")
            let service = MockUploadService()
            service.discardBytes = true
            try await MultipartUploader.upload(original, file: large, service: service) { _, _ in }
            expect(service.putCount == 256 && service.largestBlock == FileIntegrity.blockSize && service.expectedSize == original.size, "1 GiB upload uses 256 bounded parts")
            print("1 GiB SHA256=\(original.sha256) CRC64=\(original.crc64)")
        }
        print("Passed \(assertions) native upload assertions (synthetic files / mock service; no COS connection).")
    }
}
