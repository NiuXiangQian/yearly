#if YEARLY_INBOX_TESTS && targetEnvironment(simulator)
import SwiftUI
import Foundation

/// Only ./scripts/ios.sh test-inbox compiles this host. Keep the real app delegate,
/// notification center, foreground polling interval, tab navigation and photo pager.
struct InboxTestHost: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var session: NativeSession
    @StateObject private var queue = UploadQueue()
    @State private var ready = false

    init() {
        precondition(Bundle.main.bundleIdentifier == "family.yearly.inbox-check")
        if InboxHTTP.rail && !CommandLine.arguments.contains("--keep-rail-side") {
            UserDefaults.standard.removeObject(forKey: "timeline.railOnRight")
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InboxHTTP.self]
        let site = SiteOrigin("https://inbox.invalid/yearly/")!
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
            if ready && InboxHTTP.review {
                Color.clear.sheet(isPresented: .constant(true)) {
                    NativeSharingView(session: session, batch: .init(name: "海边假期", shareableCount: InboxHTTP.total - 1))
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
            if InboxHTTP.organize, let scope = session.cacheScope {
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
    static let review = CommandLine.arguments.contains("--share-review")
    static let rail = CommandLine.arguments.contains("--date-rail")
    static let organize = CommandLine.arguments.contains("--smart-organize")
    nonisolated(unsafe) private static var savedStory: [String: Any]?
    nonisolated(unsafe) private static var failSaveOnce = CommandLine.arguments.contains("--fail-smart-save")
    nonisolated(unsafe) private static var reviewed = Set<Int>()
    static let total = CommandLine.arguments.contains("--large-share") ? 405 : 123
    private static let lock = NSLock()
    private static let start = Date()
    nonisolated(unsafe) private static var arrived = false
    nonisolated(unsafe) private static var failNext = CommandLine.arguments.contains("--fail-page")
    nonisolated(unsafe) private static var failJump = CommandLine.arguments.contains("--fail-jump")
    nonisolated(unsafe) private static var unread = Set([101, 102, 103])

    static func arrive() { lock.withLock { arrived = true } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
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
        let visible = Self.background ? Self.arrived : Date().timeIntervalSince(Self.start) > 4
        if Self.organize, let result = smartResponse(url) { return result }
        switch url.path {
        case "/yearly/api/auth/me":
            return ["id": 1, "username": "viewer", "role": Self.review || Self.rail || Self.organize ? "admin" : "viewer", "csrf_token": "test"] as [String: Any]
        case "/yearly/api/shares" where Self.review:
            return [["id": 61, "title": "周末看海", "start_date": "2026-04-03", "end_date": "2026-04-04",
                     "expires_at": "2026-04-04T12:00:00Z", "expired": true, "revoked": false,
                     "scope": "selection", "selected_count": 3, "can_copy": true, "profile_ids": [Int](),
                     "card_description": "海边的相册"] as [String: Any]]
        case "/yearly/api/shares/preview", "/yearly/api/shares/61/copy/preview":
            guard Self.review else { return [:] as [String: Any] }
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
        case "/yearly/api/children", "/yearly/api/uploaders":
            return []
        case "/yearly/api/timeline":
            if Self.rail { return timeline(url) }
            return ["items": [], "years": [], "dates": [], "total": 0] as [String: Any]
        case "/yearly/api/family/updates/read":
            if request.httpMethod == "POST" { Self.unread.subtract(readIDs()) }
        case "/yearly/api/family/updates", "/yearly/api/family/updates/summary":
            break
        case let path where path.hasPrefix("/yearly/api/media/"):
            if path.hasSuffix("/visits") { return ["visit_count": 1] }
            return photo(Int(url.lastPathComponent) ?? 1)
        default:
            return [:] as [String: Any]
        }
        let unread = visible && !Self.rail && !Self.organize ? Self.unread : []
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
        let dates = (2022...2026).reversed().flatMap { year in
            ["12-24", "10-06", "08-18", "06-02", "04-14", "02-03"].map { "\(year)-\($0)" }
        }
        let anchor = query.first { $0.name == "anchor_day" }?.value
        let index = dates.firstIndex(of: anchor ?? "") ?? 0
        let before = query.contains { $0.name == "before" }
        let window = before ? max(0, index - 2)..<index : index..<min(dates.count, index + 5)
        var items: [[String: Any]] = []
        let removed = CommandLine.arguments.contains("--removed-day") && anchor != nil ? "2024-12-24" : nil
        for day in window where dates[day] != removed {
            for offset in 1...6 {
                let id = day * 6 + offset
                let file: [String: Any] = ["id": id, "file_role": "original", "file_size": 1200,
                    "original_filename": "photo.jpg", "mime_type": "image/jpeg"]
                var item: [String: Any] = ["id": id, "kind": "media", "title": "看海 \(id)", "owner_id": 1,
                    "media_type": "photo", "files": [file], "timeline_day": dates[day],
                    "uploaded_at": dates[day] + "T04:00:00"]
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
         "title": "照片 \(id)", "owner_id": 2, "owner_name": "糖果的爸爸", "kind": "media", "upload_batch_id": Self.batchID,
         "media_type": "photo", "timeline_day": "2026-04-03", "uploaded_at": "2026-05-01T06:00:00"]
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
