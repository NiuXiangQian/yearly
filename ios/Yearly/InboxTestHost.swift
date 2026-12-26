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
            } else {
                ProgressView()
            }
        }
        .task {
            await session.restore()
            session.invalidateCachedLists()
            await FamilyAlerts.shared.refresh(session)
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
        switch url.path {
        case "/yearly/api/auth/me":
            return ["id": 1, "username": "viewer", "role": Self.review || Self.rail ? "admin" : "viewer", "csrf_token": "test"] as [String: Any]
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
        let unread = visible && !Self.rail ? Self.unread : []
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

    private func readIDs() -> [Int] {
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
        return (try? JSONDecoder().decode([String: [Int]].self, from: body))?["ids"] ?? []
    }
}
#endif
