#if YEARLY_INBOX_TESTS && targetEnvironment(simulator)
import SwiftUI
import Foundation

/// Only ./scripts/ios.sh test-inbox compiles this host. Keep the real app delegate,
/// notification center, foreground polling interval, tab navigation and photo pager.
struct InboxTestHost: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session: NativeSession
    @StateObject private var queue: UploadQueue
    @State private var ready = false
    @State private var writing = false
    @State private var savedScope = ""

    init() {
        precondition(Bundle.main.bundleIdentifier == "family.yearly.inbox-check" ||
                     (InboxHTTP.search && Bundle.main.bundleIdentifier == "family.yearly.search-check"))
        if InboxHTTP.rail && !CommandLine.arguments.contains("--keep-rail-side") {
            UserDefaults.standard.removeObject(forKey: "timeline.railOnRight")
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InboxHTTP.self]
        NativeMediaNetwork.testProtocol = InboxHTTP.self
        let site = SiteOrigin("https://inbox.invalid/yearly/")!
        if InboxHTTP.receipts {
            let store = try! UploadStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fixture-queue"))
            let first = UploadConfirmation(id: UUID(), order: 1)
            let second = UploadConfirmation(id: UUID(), order: 2)
            try! store.save((101...103).map { id in
                var item = UploadItem(assetIdentifier: "\(id)", site: site.url.absoluteString, ownerID: 1,
                                      name: "\(id).jpg", mediaType: "photo", phase: .complete)
                item.mediaID = id
                item.confirmed = true
                item.inUploadBatch = true
                item.batchName = "海边"
                item.confirmation = id == 103 ? second : first
                return item
            })
            _queue = StateObject(wrappedValue: UploadQueue(store: store))
        } else {
            _queue = StateObject(wrappedValue: UploadQueue())
        }
        if InboxHTTP.diary {
            let key = "diary-draft|\(site.url.absoluteString)|1|2026-04-03|"
            if CommandLine.arguments.contains("--text-only") {
                UserDefaults.standard.set(["title": "四月", "content": "春游"], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        let preference = "family-alerts|" + site.url.absoluteString + "|1"
        UserDefaults.standard.removeObject(forKey: "family-batch-last|" + site.url.absoluteString + "|1")
        if InboxHTTP.background {
            // Exercise first sign-in with no stored choice, even on repeat runs.
            UserDefaults.standard.removeObject(forKey: preference)
        } else {
            // Unrelated UI tests use an opted-out mock account.
            UserDefaults.standard.register(defaults: [preference: false])
        }
        _session = StateObject(wrappedValue: NativeSession(site: site, store: InboxCredentials(),
                                                         transport: URLSession(configuration: config)))
    }

    var body: some View {
        Group {
            if ready && InboxHTTP.receipts {
                NativeUploadView(queue: queue, session: session, profileRevision: 0,
                                 requestedDay: .constant(nil), onTimeline: {})
            } else if ready && InboxHTTP.diary {
                VStack {
                    Button("新建日记") { writing = true }
                    Text(savedScope)
                }
                .sheet(isPresented: $writing) {
                    NativeDiaryEditor(session: session, profiles: [], request: .init(day: "2026-04-03")) {
                        savedScope = InboxHTTP.submittedScope()
                    }
                }
            } else if ready && InboxHTTP.review {
                Color.clear.sheet(isPresented: .constant(true)) {
                    if InboxHTTP.filtered {
                        NativeSharingView(session: session, input: .init(profiles: [2],
                            start: NativeDay.date("2026-04-03"), end: NativeDay.date("2026-04-04"), omitted: ["媒体类型"]))
                    } else {
                        NativeSharingView(session: session, batch: .init(name: "海边假期", shareableCount: InboxHTTP.total - 1))
                    }
                }
            } else if ready {
                NativeAppShell(session: session, queue: queue, appearance: .constant(.system), editSite: {})
                    .preferredColorScheme(CommandLine.arguments.contains("--smart-dark") ? .dark : nil)
            } else {
                ProgressView()
            }
        }
        .task {
            await session.restore()
            session.invalidateCachedLists()
            await FamilyAlerts.shared.refresh(session)
            if InboxHTTP.organize || InboxHTTP.search, let scope = session.cacheScope {
                let format = UIGraphicsImageRendererFormat.default()
                format.scale = 1
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180), format: format)
                for i in 1001...1086 {
                    let tile = renderer.image { context in
                        UIColor(hue: CGFloat((i - 1000) % 9) / 18 + 0.10, saturation: 0.25, brightness: 0.82, alpha: 1).setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
                        ("\(i - 1000)" as NSString).draw(at: CGPoint(x: 108, y: 70),
                            withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24), .foregroundColor: UIColor.black])
                    }
                    for purpose in i <= 1008 ? ["thumbnail", "preview"] : ["thumbnail"] {
                        NativeImageCache.insert(tile, for: "\(scope)|\(i)|\(i)|\(purpose)")
                    }
                }
            }
            ready = true
        }
        .onChange(of: phase) { newPhase in
            guard newPhase == .background, InboxHTTP.background, FamilyAlerts.shared.enabled else { return }
            // Simulate an OS wake-up. The notification itself and its tap are real.
            let token = UIApplication.shared.beginBackgroundTask(withName: "Inbox test")
            Task { @MainActor in
                defer { if token != .invalid { UIApplication.shared.endBackgroundTask(token) } }
                try? await Task.sleep(for: .seconds(1))
                InboxHTTP.arrive()
                await FamilyAlerts.shared.refresh(session, background: true)
            }
        }
    }
}

private struct InboxCredentials: SessionCredentialStore {
    func read(site: String) throws -> SessionCredential? {
        SessionCredential(value: "test", expires: Date().addingTimeInterval(3600))
    }
    func write(_ credential: SessionCredential?, site: String) throws {}
}

/// Per-launch mailbox. The response depends on the IDs actually acknowledged by the app.
private final class InboxHTTP: URLProtocol {
    static let batchID = "e97be90e-1c0d-482d-87fe-38f2cebfd88f"
    static let background = CommandLine.arguments.contains("--background-inbox")
    static let previewTest = CommandLine.arguments.contains("--retry-preview")
    // Each retry test starts without the previous run's successful preview on disk.
    private static let fileOffset = previewTest ? Int.random(in: 100_000...999_999_000) : 8000
    nonisolated(unsafe) private static var previewFailures = 2
    nonisolated(unsafe) private static var pinned = false
    static let receipts = CommandLine.arguments.contains("--upload-receipts")
    static let diary = CommandLine.arguments.contains("--diary-draft")
    nonisolated(unsafe) private static var diaryVisibility: Bool?
    static func submittedScope() -> String {
        lock.withLock { diaryVisibility.map { $0 ? "已提交家人可见" : "已提交仅管理员可见" } ?? "缺少可见范围" }
    }
    static let review = CommandLine.arguments.contains("--share-review")
    static let filtered = CommandLine.arguments.contains("--filtered-share")
    static let profileDetail = CommandLine.arguments.contains("--profile-detail")
    static let rail = CommandLine.arguments.contains("--date-rail")
    static let memberAlbum = CommandLine.arguments.contains("--member-album")
    static let organize = CommandLine.arguments.contains("--smart-organize")
    static let search = CommandLine.arguments.contains("--search-feed")
    nonisolated(unsafe) private static var savedStory: [String: Any]?
    nonisolated(unsafe) private static var failSaveOnce = CommandLine.arguments.contains("--fail-smart-save")
    nonisolated(unsafe) private static var reviewed = Set<Int>()
    static let total = CommandLine.arguments.contains("--large-share") ? 405 : 123
    private static let lock = NSLock()
    private static let start = Date()
    nonisolated(unsafe) private static var arrived = false
    nonisolated(unsafe) private static var failNext = CommandLine.arguments.contains("--fail-page")
    nonisolated(unsafe) private static var interruptedSearch = false
    nonisolated(unsafe) private static var failJump = CommandLine.arguments.contains("--fail-jump")
    nonisolated(unsafe) private static var unread = Set([101, 102, 103])

    static func arrive() { lock.withLock { arrived = true } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var pending: DispatchWorkItem?
    override func stopLoading() { pending?.cancel() }

    override func startLoading() {
        let url = request.url!
        if url.path == "/yearly/api/cached-preview" {
            let data = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).pngData { context in
                UIColor.systemGreen.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if Self.search && url.path == "/yearly/api/ai-search" { searchStream(url); return }
        if url.path == "/yearly/api/timeline", url.query?.contains("anchor_day=") == true,
           url.query?.contains("before=true") != true, CommandLine.arguments.contains("--slow-jump") {
            Thread.sleep(forTimeInterval: 2.5)
        }
        if url.path == "/yearly/api/timeline", url.query?.contains("anchor_day=") == true,
           url.query?.contains("before=true") != true,
           Self.lock.withLock({ let fail = Self.failJump; Self.failJump = false; return fail }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if url.path == "/yearly/api/shares/preview", url.query == "offset=40",
           Self.lock.withLock({ let fail = Self.failNext; Self.failNext = false; return fail }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if Self.organize, request.httpMethod == "POST", url.path == "/yearly/api/events",
           Self.lock.withLock({ let fail = Self.failSaveOnce; Self.failSaveOnce = false; return fail }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let payload = Self.lock.withLock { responseBody(url) }
        let data = try! JSONSerialization.data(withJSONObject: payload)
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func responseBody(_ url: URL) -> Any {
        let visible = Self.previewTest || (Self.background ? Self.arrived : Date().timeIntervalSince(Self.start) > 4)
        if Self.search, let result = searchResponse(url) { return result }
        if Self.organize, let result = smartResponse(url) { return result }
        switch url.path {
        case "/yearly/api/events" where Self.diary && request.httpMethod == "POST":
            Self.diaryVisibility = requestFields()["share_allowed"] as? Bool
            return ["id": 1]
        case "/yearly/api/family/selection" where Self.receipts:
            let ids = requestFields()["ids"] as? [Int] ?? []
            return ["items": ids.map(photo)]
        case "/yearly/api/auth/me" where Self.diary || Self.receipts || Self.memberAlbum:
            return ["id": 1, "username": "writer", "role": "member", "csrf_token": "test"] as [String: Any]
        case "/yearly/api/auth/me" where Self.rail && CommandLine.arguments.contains("--viewer"):
            return ["id": 1, "username": "viewer", "role": "viewer", "csrf_token": "test"] as [String: Any]
        case "/yearly/api/auth/me":
            return ["id": 1, "username": "viewer", "role": Self.review || Self.rail || Self.organize || (Self.profileDetail && !CommandLine.arguments.contains("--viewer")) ? "admin" : "viewer", "csrf_token": "test"] as [String: Any]
        case "/yearly/api/shares/bounds" where Self.filtered:
            return ["earliest": "2020-01-01", "latest": "2026-05-01"]
        case "/yearly/api/shares" where Self.review:
            return [["id": 61, "title": "周末看海", "start_date": "2026-04-03", "end_date": "2026-04-04",
                     "expires_at": "2026-04-04T12:00:00Z", "expired": true, "revoked": false,
                     "scope": "selection", "selected_count": 3, "can_copy": true, "profile_ids": [Int](),
                     "card_description": "海边的相册"] as [String: Any]]
        case "/yearly/api/shares/preview", "/yearly/api/shares/61/copy/preview":
            guard Self.review else { return [:] as [String: Any] }
            if Self.filtered {
                let body = requestFields()
                guard body["profile_ids"] as? [Int] == [2],
                      body["start_date"] as? String == "2026-04-03",
                      body["end_date"] as? String == "2026-04-04" else { return ["error": "wrong scope"] }
            }
            let copying = url.path.contains("/copy/")
            let total = copying ? 3 : Self.total
            let diaries = copying ? 0 : 1
            let offset = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "offset" }?.value ?? "") ?? 0
            let end = min(offset + 40, total)
            let changed = offset > 0 && CommandLine.arguments.contains("--changed-scope")
            var result: [String: Any] = ["media_count": total - diaries, "event_count": diaries, "dynamic": !copying,
                                         "revision": changed ? "updated" : "initial"]
            if end < total { result["next_offset"] = end }
            result["items"] = (min(offset, end)..<end).map { index -> [String: Any] in
                if index == 7 {
                    return ["kind": "event", "id": 1, "day": "2026-04-03", "title": "看海日记",
                            "content": "今天第一次在沙滩上捡到了贝壳。"]
                }
                return ["kind": "media", "id": index + 1, "thumbnail_file_id": index + 1,
                        "day": "2026-04-03", "title": "海边的第 \(index + 1) 张",
                        "child_ages": [["name": "小禾", "age": "2 岁"]],
                        "media_type": index == 1 ? "video" : index == 4 ? "live_photo" : "photo"]
            }
            return result
        case "/yearly/api/children" where Self.profileDetail:
            return [
                ["id": 1, "name": "小禾", "nickname": "禾禾", "profile_type": "child", "status": "active",
                 "birthday": "2024-02-29", "growth_enabled": true, "gender": "女", "relationship": "女儿",
                 "birth_time": "09:05:00", "avatar_media_id": 1, "theme_color": "#277D75"] as [String: Any],
                ["id": 2, "name": "麦子", "nickname": "", "profile_type": "pet", "status": "active",
                 "species": "狗", "breed": "金毛寻回犬"] as [String: Any],
            ]
        case "/yearly/api/audit-logs" where Self.profileDetail:
            return ["items": [], "total": 0] as [String: Any]
        case "/yearly/api/children", "/yearly/api/uploaders":
            return []
        case "/yearly/api/media/2/favorite/pin" where Self.rail:
            Self.pinned = request.httpMethod == "PUT"
            return ["is_pinned": Self.pinned]
        case "/yearly/api/media/2" where Self.rail:
            var item = photo(2)
            item["is_favorite"] = true
            item["is_pinned"] = Self.pinned
            return item
        case "/yearly/api/timeline" where Self.rail && url.query?.contains("favorites_only=true") == true:
            var first = photo(1)
            var second = photo(2)
            first["is_favorite"] = true
            second["is_favorite"] = true
            second["is_pinned"] = Self.pinned
            return ["items": Self.pinned ? [second, first] : [first, second], "total": 2] as [String: Any]
        case "/yearly/api/timeline":
            if Self.rail { return timeline(url) }
            return ["items": [], "years": [], "dates": [], "total": 0] as [String: Any]
        case "/yearly/api/family/updates/read":
            if request.httpMethod == "POST" { Self.unread.subtract(readIDs()) }
        case "/yearly/api/family/updates", "/yearly/api/family/updates/summary":
            break
        case let path where path.hasPrefix("/yearly/api/media/"):
            if path.hasSuffix("/visits") { return ["visit_count": 1] }
            if path.hasSuffix("/url") {
                if Self.previewTest && path.hasPrefix("/yearly/api/media/1/") {
                    if url.query?.contains("purpose=thumbnail") == true { return ["status": "failed"] }
                    if Self.previewFailures > 0 {
                        Self.previewFailures -= 1
                        return ["status": "failed"]
                    }
                }
                return ["status": "ready", "url": "https://inbox.invalid/yearly/api/cached-preview"]
            }
            return photo(Int(url.lastPathComponent) ?? 1)
        default:
            return [:] as [String: Any]
        }
        let unread = visible && !Self.profileDetail && !Self.rail && !Self.organize && !Self.search ? Self.unread : []
        var payload: [String: Any] = ["unread": unread.count, "latest_id": unread.max() ?? 0]
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if url.path.hasSuffix("/summary") {
            let after = query.first { $0.name == "after" }?.value.flatMap(Int.init) ?? 0
            let alert: [String: Any] = ["batch_id": Self.batchID, "last_id": 103, "photos": 3,
                                        "videos": 0, "uploader": "糖果的爸爸"]
            payload["batches"] = !unread.isEmpty && after < 103 ? [alert] : []
        }
        if url.path.hasSuffix("/updates") {
            let requested = query.first { $0.name == "batch_id" }?.value
            if let requested, requested != Self.batchID { return ["items": [], "unread": 0, "latest_id": 0] as [String: Any] }
            if requested == Self.batchID {
                payload["batch"] = ["batch_id": Self.batchID, "last_id": 103, "photos": 3,
                                    "videos": 0, "uploader": "糖果的爸爸"] as [String: Any]
            }
            let onlyUnread = url.query?.contains("unread_only=true") == true
            payload["items"] = (1...3).filter { visible && (!onlyUnread || unread.contains(104 - $0)) }.map(photo)
        }
        return payload
    }

    private func timeline(_ url: URL) -> [String: Any] {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(URLQueryItem(name: "media_type", value: "video")), !CommandLine.arguments.contains("--rail-badges") {
            return ["items": [], "dates": [], "total": 0]
        }
        let dates = (2022...2026).reversed().flatMap { year in
            ["12-24", "10-06", "08-18", "06-02", "04-14", year == 2025 ? "01-01" : "02-03"].map { "\(year)-\($0)" }
        }
        let anchor = query.first { $0.name == "anchor_day" }?.value
        let index = dates.firstIndex(of: anchor ?? "") ?? 0
        let before = query.contains { $0.name == "before" }
        let window = before ? max(0, index - 2)..<index : index..<min(dates.count, index + 5)
        var items: [[String: Any]] = []
        let removed = CommandLine.arguments.contains("--removed-day") && anchor != nil ? "2024-02-03" : nil
        for day in window where dates[day] != removed {
            for offset in 1...6 {
                let id = day * 6 + offset
                let file: [String: Any] = ["id": id, "file_role": "original", "file_size": 1200,
                    "original_filename": "photo.jpg", "mime_type": "image/jpeg"]
                var item: [String: Any] = ["id": id, "kind": "media", "title": "看海 \(id)", "owner_id": 1,
                    "media_type": "photo", "files": [file], "timeline_day": dates[day],
                    "uploaded_at": dates[day] + "T04:00:00"]
                if Self.memberAlbum && id == 1 { item["owner_id"] = 2 }
                if CommandLine.arguments.contains("--diary-year-start"), dates[day] == "2024-02-03" {
                    item["kind"] = "event"
                    item["files"] = []
                }
                if CommandLine.arguments.contains("--rail-badges") {
                    item["media_type"] = id == 9 ? "live_photo" : "video"
                    if id != 9 { item["duration_ms"] = id == 3 ? 3_685_000 : 12_000 }
                    if id == 6 { item["is_favorite"] = true }
                }
                if CommandLine.arguments.contains("--day-ages") {
                    item["taken_at_local"] = dates[day] + "T08:30:00"
                    var children: [[String: Any]] = [["id": 3, "name": "豆豆", "nickname": "", "profile_type": "pet", "age": "4 岁"]]
                    if day == 0 && offset >= 5 || day == 1 && offset == 1 {
                        children.append(["id": 1, "name": "小禾", "nickname": "禾禾", "profile_type": "child",
                                         "age": day == 0 ? "8 个月 12 天" : "5 个月 24 天"])
                    }
                    item["children"] = children
                }
                items.append(item)
            }
        }
        var page: [String: Any] = ["items": items, "dates": dates.filter { $0 != removed }, "total": removed == nil ? 180 : 174]
        if CommandLine.arguments.contains("--day-ages"), query.contains(URLQueryItem(name: "include_day_ages", value: "true")) {
            // Only the off-page exposure includes 小满. A client using the visible tiles would omit this age.
            page["split_day_ages"] = [dates[1]: [["name": "禾禾", "age": "5 个月 24 天"], ["name": "小满", "age": "3 岁 2 个月"]]]
        }
        return page
    }

    private func photo(_ id: Int) -> [String: Any] {
        ["id": id, "notice_id": 104 - id, "unread": Self.unread.contains(104 - id),
         "title": "照片 \(id)", "owner_id": Self.memberAlbum && id != 1 ? 1 : 2, "owner_name": "糖果的爸爸", "kind": "media", "upload_batch_id": Self.batchID, "upload_batch_total": 3,
         "media_type": "photo", "timeline_day": "2026-04-03", "uploaded_at": "2026-05-01T06:00:00",
         "files": [["id": Self.fileOffset + id, "file_role": "original", "file_size": 1200,
                    "original_filename": "fixture.jpg", "mime_type": "image/jpeg"] as [String: Any]]]
    }

    // Only the simulator host sees these records. Use numbered tiles so a wrong selection is visible.
    private func smartPhoto(_ i: Int) -> [String: Any] {
        let file: [String: Any] = ["id": i, "file_role": "original", "file_size": 1200,
            "original_filename": "fixture-\(i).jpg", "mime_type": "image/jpeg", "sha256": "sample-\(i)"]
        let offset = i - 1001
        var item: [String: Any] = ["id": i, "kind": "media", "media_type": "photo", "title": "海边 \(offset + 1)",
            "timeline_day": "2026-12-24", "width": 640, "height": 480, "owner_id": 1, "files": [file],
            "taken_at_local": String(format: "2026-12-24T%02d:%02d:%02d", 9 + offset / 60, offset < 6 ? 0 : offset % 60, offset < 6 ? offset : 0),
            "is_favorite": i == 1003, "tags": ["沙滩"], "share_allowed": true]
        if offset < 6 { item["capture_stack"] = "beach" }
        return item
    }

    private func smartResponse(_ url: URL) -> Any? {
        switch url.path {
        case "/yearly/api/children":
            return [["id": 1, "name": "小禾", "nickname": "禾禾", "profile_type": "child"],
                    ["id": 2, "name": "小满", "nickname": "", "profile_type": "child"],
                    ["id": 3, "name": "豆豆", "nickname": "", "profile_type": "pet", "species": "狗"]] as [[String: Any]]
        case "/yearly/api/timeline":
            let events = Self.savedStory.map { [$0] } ?? []
            if url.query?.contains("q=") == true { return ["items": events, "total": events.count] as [String: Any] }
            let rows = (1001...1086).map(smartPhoto) + events
            return ["items": rows, "total": rows.count, "dates": ["2026-12-24"]] as [String: Any]
        case "/yearly/api/faces/review":
            let rows = (1001...1008).filter { !Self.reviewed.contains($0) }.map { id -> [String: Any] in
                let ambiguous = id > 1006
                let options: [[String: Any]] = [
                    ["child_id": 1, "name": "禾禾", "reference_thumbnail": "", "similarity": ambiguous ? 0.72 : 0.92],
                    ["child_id": 2, "name": "小满", "reference_thumbnail": "", "similarity": 0.7]]
                return ["id": id, "ignored": false, "thumbnail": "", "review_group_id": 1001, "candidates": options,
                        "box": [0.35, 0.24, 0.3, 0.42], "media": smartPhoto(id)]
            }
            return ["items": rows, "pending_faces": rows.count, "pending_memories": rows.count,
                    "unanalysed_media": 0, "enabled": true, "ready": true, "message": ""] as [String: Any]
        case "/yearly/api/faces/review/confirm-group":
            let body = requestFields()
            guard let ids = body["face_ids"] as? [Int], let child = body["child_id"] as? Int,
                  child == 1 || child == 2, Self.reviewed.isDisjoint(with: ids) else { return [String: Bool]() }
            Self.reviewed.formUnion(ids)
            return ["confirmed": ids.count, "matching_queued": false] as [String: Any]
        case "/yearly/api/pets/review":
            return ["items": [], "pending_pets": 0, "unanalysed_media": 0] as [String: Any]
        case "/yearly/api/organization/settings":
            return ["tags_enabled": false, "people_enabled": true, "tag_rules": [String: Any](),
                    "person_rules": ["3": "automatic"], "face_excluded_child_ids": [2]] as [String: Any]
        case "/yearly/api/organization/reviews":
            return ["pending": 0, "items": []] as [String: Any]
        case "/yearly/api/curation/groups":
            return ["items": [], "group_count": 0, "unfiled_media": 0, "total_media": 86, "quality_enabled": false] as [String: Any]
        case "/yearly/api/events":
            if request.httpMethod == "POST" {
                var entry = requestFields()
                guard let ids = entry["media_ids"] as? [Int], !ids.isEmpty, Self.savedStory == nil else { return [String: Bool]() }
                entry["id"] = 901
                entry["kind"] = "event"
                entry["child_ids"] = [Int]()
                entry["can_edit"] = true
                entry["created_by"] = 1
                Self.savedStory = entry
                return entry
            }
            let items = Self.savedStory.map { [$0] } ?? []
            return ["items": items, "total": items.count] as [String: Any]
        case "/yearly/api/events/901":
            guard var entry = Self.savedStory else { return nil }
            if request.httpMethod == "PUT" {
                entry.merge(requestFields()) { _, value in value }
                Self.savedStory = entry
            }
            entry["media"] = (entry["media_ids"] as? [Int] ?? []).map(smartPhoto)
            return entry
        case let path where path.hasPrefix("/yearly/api/media/"):
            if let i = Int(url.lastPathComponent) { return smartPhoto(i) }
            return nil
        default: return nil
        }
    }

    private func searchResponse(_ url: URL) -> Any? {
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func field(_ key: String) -> String? { parameters.first { $0.name == key }?.value }
        switch url.path {
        case "/yearly/api/ai-search/status":
            return ["enabled": true, "total": 86, "indexed": 85, "failed": 0] as [String: Any]
        case "/yearly/api/ai-search/results/overlap":
            let page = Int(field("page") ?? "") ?? 2
            let ids = page == 2 ? [1004, 1005] : [1012]
            return ["items": ids.map(smartPhoto), "page": page, "total": 5,
                    "page_size": 2, "search_id": "overlap"] as [String: Any]
        case "/yearly/api/ai-search/results/shore":
            return ["items": (1021...1040).map(smartPhoto), "page": 2, "total": 40,
                    "page_size": 20, "search_id": "shore"] as [String: Any]
        case "/yearly/api/timeline" where field("q") != nil:
            var rows: [[String: Any]] = []
            if field("child_id") == "1" {
                rows = (1005...1010).map(smartPhoto)
                if field("media_type") == "video" {
                    var video = smartPhoto(1011)
                    video["media_type"] = "video"
                    video["duration_ms"] = 8500
                    rows = [video]
                }
            }
            if field("q") == "overlap" { rows = (1001...1005).map(smartPhoto) }
            if field("q") == "retry" { rows = [smartPhoto(1013)] }
            if field("q") == "shore", field("include_search_text") == "true" {
                rows = [smartPhoto(1001), ["id": 1001, "kind": "event", "title": "海边日记", "start_at": "2026-12-24"]]
            }
            return ["items": rows, "total": rows.count] as [String: Any]
        default:
            return smartResponse(url)
        }
    }

    private func searchStream(_ url: URL) {
        let term = requestFields()["query"] as? String
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        func frame(_ name: String, _ payload: [String: Any]) -> Data {
            var data = Data("event: \(name)\ndata: ".utf8)
            data.append(try! JSONSerialization.data(withJSONObject: payload))
            data.append(Data("\n\n".utf8))
            return data
        }
        var first = frame("stage", ["stage": "matching"])
        if term == "retry", Self.lock.withLock({ () -> Bool in
            defer { Self.interruptedSearch = true }
            return !Self.interruptedSearch
        }) {
            first.append(frame("result", smartPhoto(1014)))
            first.append(frame("error", ["status": 503, "detail": "家庭站点暂时无法搜索"]))
            client?.urlProtocol(self, didLoad: first)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let overlapping = term == "overlap"
        let ids = overlapping ? [1001, 1002, 1003] : term == "shore" ? Array(1001...1020) : [1066]
        for id in ids.prefix(3) { first.append(frame("result", smartPhoto(id))) }
        client?.urlProtocol(self, didLoad: first)
        var tail = Data()
        for id in ids.dropFirst(3) { tail.append(frame("result", smartPhoto(id))) }
        tail.append(frame("done", ["item_ids": overlapping ? [1001, 1002] : ids,
                                   "total": overlapping ? 5 : term == "shore" ? 40 : 1, "indexed": 85,
                                   "page": 1, "page_size": overlapping ? 2 : 20, "search_id": term ?? "",
                                   "filters": ["profile_ids": [1], "scene": "海边"]]))
        let completion = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: tail)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        pending = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + (term == "shore" ? 7 : 0), execute: completion)
    }

    private func readIDs() -> [Int] { requestFields()["ids"] as? [Int] ?? [] }
    private func requestFields() -> [String: Any] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
        }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
}
#endif
