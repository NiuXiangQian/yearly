import Foundation
import Combine
import Security
import CryptoKit

func nativeQueryPath(_ path: String, _ parameters: [URLQueryItem]) -> String {
    var query = URLComponents()
    query.queryItems = parameters
    // Query parsing on the server treats a bare plus sign as a space.
    return path + "?" + (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
}

struct NativeAPIError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

struct NativeSearchCompletion: Decodable {
    struct Filters: Decodable {
        let start: String?
        let end: String?
        let profile_ids: [Int]
        let media_type: String?
    }

    let item_ids: [Int]
    let search_id: String
    let page: Int
    let total: Int
    let page_size: Int
    let indexed: Int?
    let filters: Filters?
}

private struct NativeSearchStage: Decodable { let stage: String }
private struct NativeSearchFailure: Decodable { let status: Int; let detail: String }
private struct NativeMediaVisit: Decodable { let visit_count: Int }

struct SessionCredential: Codable {
    let value: String
    let expires: Date
}
protocol SessionCredentialStore {
    func read(site: String) throws -> SessionCredential?
    func write(_ credential: SessionCredential?, site: String) throws
}
struct KeychainSessionStore: SessionCredentialStore {
    private let service = "family.yearly.native-session"
    private func query(_ site: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: site]
    }
    func read(site: String) throws -> SessionCredential? {
        var query = query(site)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw UploadFailure(message: "无法读取安全登录状态，请解锁设备后重试。")
        }
        return try JSONDecoder().decode(SessionCredential.self, from: data)
    }
    func write(_ credential: SessionCredential?, site: String) throws {
        let query = query(site)
        guard let credential else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw UploadFailure(message: "无法清除安全登录状态，请解锁设备后重试。")
            }
            return
        }
        let data = try JSONEncoder().encode(credential)
        let changes: [String: Any] = [kSecValueData as String: data,
                                      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw UploadFailure(message: "无法安全保存登录状态，请解锁设备后重试。") }
    }
}

struct LoginCaptcha: Decodable {
    let id: String
    let image: String
    let piece: String
    let width: Int
    let height: Int
    let piece_size: Int

    var backgroundPNG: Data? { Self.png(image) }
    var piecePNG: Data? { Self.png(piece) }
    private static func png(_ value: String) -> Data? {
        let prefix = "data:image/png;base64,"
        guard value.hasPrefix(prefix) else { return nil }
        return Data(base64Encoded: String(value.dropFirst(prefix.count)))
    }
}

@MainActor final class NativeSession: ObservableObject {
    private static let mediaVisitCacheCategory = "media-visit-lists"
    let site: SiteOrigin
    @Published private(set) var account: UploadAccount?
    @Published private(set) var restoring = true
    @Published var error = ""
    private let store: SessionCredentialStore
    private let transport: URLSession
    private var credential: SessionCredential?
    private var generation = 0
    private var accountRevision = 0
    private(set) var cacheRevision = 0
    private var mediaVisitCacheRevision = 0
    let uploadsChanged = PassthroughSubject<Void, Never>()
    let favoriteChanged = PassthroughSubject<(id: Int, value: Bool), Never>()
    let mediaVisited = PassthroughSubject<(id: Int, count: Int), Never>()
    let localCache: NativeLocalCache
    var cacheScope: String? { account.map { "\(site.url.absoluteString)|\($0.id)" } }
    var isAdmin: Bool { account?.role == "admin" }
    var canEdit: Bool { ["admin", "member"].contains(account?.role ?? "") }
    private var siteKey: String { site.url.absoluteString }
    init(site: SiteOrigin, store: SessionCredentialStore = KeychainSessionStore(),
         transport: URLSession? = nil, cacheDirectory: URL? = nil) {
        self.site = site
        self.store = store
        self.localCache = NativeLocalCache(directory: cacheDirectory)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        self.transport = transport ?? URLSession(configuration: config, delegate: UploadRedirectPolicy(), delegateQueue: nil)
    }
    func cookies() -> [HTTPCookie] {
        if let credential, credential.expires <= Date() { expire() }
        guard account != nil, let credential, credential.expires > Date(), let host = site.url.host,
              let cookie = HTTPCookie(properties: [.name: "yearly_session", .value: credential.value,
                .domain: host, .path: site.basePath, .secure: "TRUE", .expires: credential.expires]) else { return [] }
        return [cookie]
    }
    private func apiRequest(_ path: String, method: String, body: Data?, authenticated: Bool) throws -> (URLRequest, SessionCredential?) {
        guard path.hasPrefix("/"), let url = URL(string: "api" + path, relativeTo: site.url)?.absoluteURL, site.contains(url) else {
            throw UploadFailure(message: "无效的家庭站点请求。")
        }
        let usedCredential = authenticated ? credential : nil
        if authenticated && (usedCredential == nil || usedCredential!.expires <= Date()) {
            expire()
            throw NativeAPIError(status: 401, message: "请先登录家庭账号。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if path.hasPrefix("/organization/run") { request.timeoutInterval = 300 }
        if path.hasPrefix("/curation/media/") && path.hasSuffix("/quality") { request.timeoutInterval = 180 }
        if path == "/ai-search" { request.timeoutInterval = 150 }
        if path.hasSuffix("/card-copy-options") { request.timeoutInterval = 40 }
        if path.hasPrefix("/faces/media/") && path.hasSuffix("/analyze") { request.timeoutInterval = 180 }
        if path.hasPrefix("/faces/analyze-next") || path.hasPrefix("/pets/") && path.contains("analyze") {
            request.timeoutInterval = 180
        }
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let usedCredential { request.setValue("yearly_session=\(usedCredential.value)", forHTTPHeaderField: "Cookie") }
        if method != "GET" {
            request.setValue(site.origin, forHTTPHeaderField: "Origin")
            if authenticated { request.setValue(account?.csrf_token, forHTTPHeaderField: "X-CSRF-Token") }
        }
        return (request, usedCredential)
    }

    private func apiError(_ http: HTTPURLResponse, data: Data, usedCredential: SessionCredential?) -> NativeAPIError {
        if http.statusCode == 401, let usedCredential, credential?.value == usedCredential.value { expire() }
        let detail = nativeResponseDetail(data)
        return NativeAPIError(status: http.statusCode, message: detail ?? "家庭站点请求失败（\(http.statusCode)）。")
    }

    private func send(_ path: String, method: String = "GET", body: Data? = nil, authenticated: Bool = true) async throws -> (Data, HTTPURLResponse) {
        let (request, usedCredential) = try apiRequest(path, method: method, body: body, authenticated: authenticated)
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UploadFailure(message: "家庭站点响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            throw apiError(http, data: data, usedCredential: usedCredential)
        }
        return (data, http)
    }
    func restore() async {
        let current = generation
        restoring = true
        defer { restoring = false }
        do {
            credential = try store.read(site: site.url.absoluteString)
            guard let credential else { return }
            if credential.expires <= Date() { try store.write(nil, site: site.url.absoluteString); self.credential = nil; return }
            let (data, _) = try await send("/auth/me")
            guard current == generation else { return }
            let restored = try JSONDecoder().decode(UploadAccount.self, from: data)
            account = restored
            error = ""
        } catch { if current == generation { self.error = friendly(error) } }
    }
    func refreshAccount() async throws {
        guard account != nil else { return }
        let current = generation
        let revision = accountRevision
        let updated: UploadAccount = try await get("/auth/me")
        guard current == generation, revision == accountRevision, updated != account else { return }
        accountRevision += 1
        account = updated
    }
    func captcha() async throws -> LoginCaptcha {
        let (data, _) = try await send("/auth/captcha", authenticated: false)
        let challenge = try JSONDecoder().decode(LoginCaptcha.self, from: data)
        guard challenge.width > challenge.piece_size, challenge.height >= challenge.piece_size,
              challenge.piece_size > 0 else { throw UploadFailure(message: "拖动验证加载失败，请重试。") }
        return challenge
    }
    func login(username: String, password: String, captcha: LoginCaptcha, position: Int) async throws {
        generation += 1
        let current = generation
        let body = try JSONSerialization.data(withJSONObject: [
            "username": username, "password": password, "captcha_id": captcha.id, "captcha_position": position,
        ])
        let (data, response) = try await send("/auth/login", method: "POST", body: body, authenticated: false)
        guard current == generation else { throw CancellationError() }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let key = field.key as? String, let value = field.value as? String { result[key] = value }
        }
        guard let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: site.url).first(where: {
            $0.name == "yearly_session" && $0.isSecure && $0.isHTTPOnly && $0.path == site.basePath &&
            $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() == site.url.host?.lowercased()
        }), let expires = cookie.expiresDate, expires > Date(), !cookie.value.contains("\r"), !cookie.value.contains("\n") else {
            throw UploadFailure(message: "站点未提供安全会话，请检查 HTTPS 与 Cookie 路径配置。")
        }
        let account = try JSONDecoder().decode(UploadAccount.self, from: data)
        let saved = SessionCredential(value: cookie.value, expires: expires)
        try store.write(saved, site: siteKey)
        credential = saved; self.account = account; error = ""
    }
    func logout() async throws {
        if let cacheScope { localCache.clear(scope: cacheScope) }
        cacheRevision += 1
        generation += 1
        var failure: Error?
        if account != nil { do { _ = try await send("/auth/logout", method: "POST", body: Data("{}".utf8)) } catch { failure = error } }
        account = nil; credential = nil
        try store.write(nil, site: site.url.absoluteString)
        if let failure { throw failure }
    }
    func get<T: Decodable>(_ path: String, refresh: Bool = false) async throws -> T {
        guard let credential, credential.expires > Date() else {
            expire()
            throw NativeAPIError(status: 401, message: "请先登录家庭账号。")
        }
        let scope = cacheScope
        let includesMediaVisits = path.contains("include_media_visits=true")
        let cacheCategory = includesMediaVisits ? Self.mediaVisitCacheCategory : "lists"
        let visitRevision = mediaVisitCacheRevision
        let revision = cacheRevision
        let cacheKey = "accounts-v2|" + path
        let cacheable = path.range(of: #"^/(timeline|media|events|children|folders|stats|uploaders)([/?]|$)"#, options: .regularExpression) != nil && !path.contains("/url?")
            && !path.hasPrefix("/media/map")
        let cache = localCache
        if cacheable, !refresh, let scope {
            let cached = await Task.detached(priority: .userInitiated) {
                cache.data(scope: scope, key: cacheKey, category: cacheCategory)
            }.value
            try Task.checkCancellation()
            if let cached, let value = try? await Task.detached(priority: .userInitiated, operation: {
                try JSONDecoder().decode(T.self, from: cached)
            }).value, scope == cacheScope, revision == cacheRevision,
               !includesMediaVisits || visitRevision == mediaVisitCacheRevision { return value }
        }
        let (data, _) = try await send(path)
        let value = try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(T.self, from: data)
        }.value
        try Task.checkCancellation()
        if cacheable, let scope, scope == cacheScope, revision == cacheRevision,
           !includesMediaVisits || visitRevision == mediaVisitCacheRevision {
            await Task.detached(priority: .utility) {
                cache.insert(data, scope: scope, key: cacheKey, category: cacheCategory, lifetime: 300)
            }.value
        }
        return value
    }
    func invalidateCachedLists() {
        cacheRevision += 1
        if let cacheScope {
            localCache.clear(scope: cacheScope, category: "lists")
            localCache.clear(scope: cacheScope, category: Self.mediaVisitCacheCategory)
        }
    }
    func uploadCompleted() {
        invalidateCachedLists()
        uploadsChanged.send()
    }
    func setFavorite(_ id: Int, to value: Bool) async throws {
        let current = generation
        _ = try await send("/media/\(id)/favorite", method: value ? "PUT" : "DELETE")
        guard generation == current else { throw CancellationError() }
        invalidateCachedLists()
        favoriteChanged.send((id, value))
    }
    func setFavoritePin(_ id: Int, pinned: Bool) async throws {
        let current = generation
        _ = try await send("/media/\(id)/favorite/pin", method: pinned ? "PUT" : "DELETE")
        guard generation == current else { throw CancellationError() }
        invalidateCachedLists()
    }
    func recordMediaVisit(_ id: Int) async throws {
        let current = generation
        let (data, _) = try await send("/media/\(id)/visits", method: "POST", body: Data("{}".utf8))
        let visit = try JSONDecoder().decode(NativeMediaVisit.self, from: data)
        guard current == generation, let cacheScope else { return }
        mediaVisitCacheRevision += 1
        localCache.clear(scope: cacheScope, category: Self.mediaVisitCacheCategory)
        mediaVisited.send((id, visit.visit_count))
    }
    // Read-only family accounts also own their inbox and recall preferences.
    func personal<T: Decodable>(_ path: String, method: String = "POST", json: [String: Any]) async throws -> T {
        guard account != nil, ["/family/updates/read", "/family/preferences", "/family/selection"].contains(path) else {
            throw NativeAPIError(status: 403, message: "操作不可用。")
        }
        let current = generation
        let (data, _) = try await send(path, method: method, body: JSONSerialization.data(withJSONObject: json))
        guard current == generation else { throw CancellationError() }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func write(_ path: String, method: String = "PUT", json: [String: Any]) async throws {
        guard canEdit else { throw NativeAPIError(status: 403, message: "此账号为只读账号。") }
        _ = try await send(path, method: method, body: JSONSerialization.data(withJSONObject: json))
        invalidateCachedLists()
    }
    func post<T: Decodable>(_ path: String, json: [String: Any], invalidatesLists: Bool = true) async throws -> T {
        guard canEdit else { throw NativeAPIError(status: 403, message: "此账号为只读账号。") }
        let (data, _) = try await send(path, method: "POST", body: JSONSerialization.data(withJSONObject: json))
        if invalidatesLists { invalidateCachedLists() }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func put<T: Decodable>(_ path: String, json: [String: Any]) async throws -> T {
        guard canEdit else { throw NativeAPIError(status: 403, message: "此账号为只读账号。") }
        let (data, _) = try await send(path, method: "PUT", body: JSONSerialization.data(withJSONObject: json))
        invalidateCachedLists()
        return try JSONDecoder().decode(T.self, from: data)
    }
    func searchMemories<Item: Decodable & Identifiable>(_ json: [String: Any], onStage: (String) -> Void = { _ in },
        onResult: (Item) -> Void) async throws -> (NativeSearchCompletion, [Item]) where Item.ID == Int {
        let current = generation
        let (baseRequest, usedCredential) = try apiRequest("/ai-search", method: "POST",
            body: JSONSerialization.data(withJSONObject: json), authenticated: true)
        var request = baseRequest
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await transport.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw UploadFailure(message: "家庭站点响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw apiError(http, data: data, usedCredential: usedCredential)
        }
        let interrupted = UploadFailure(message: "搜索连接中断，请重试。")
        guard http.mimeType == "text/event-stream" else { throw interrupted }
        let decoder = JSONDecoder()
        var event = ""
        var items: [Int: Item] = [:]
        for try await line in bytes.lines {
            if line.hasPrefix("event:") {
                event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                continue
            }
            // The server sends one JSON value on each data line.
            guard line.hasPrefix("data:") else { continue }
            try Task.checkCancellation()
            guard current == generation else { throw CancellationError() }
            let data = Data(line.dropFirst(5).utf8)
            switch event {
            case "stage":
                onStage(try decoder.decode(NativeSearchStage.self, from: data).stage)
            case "result":
                let item = try decoder.decode(Item.self, from: data)
                items[item.id] = item
                onResult(item)
            case "done":
                let completed = try decoder.decode(NativeSearchCompletion.self, from: data)
                let ordered = completed.item_ids.compactMap { items[$0] }
                guard ordered.count == completed.item_ids.count else { throw interrupted }
                return (completed, ordered)
            case "error":
                let error = try decoder.decode(NativeSearchFailure.self, from: data)
                throw NativeAPIError(status: error.status, message: error.detail)
            default: break
            }
        }
        throw interrupted
    }
    func previewResource(mediaID: Int, fileID: Int, purpose: String, inTrash: Bool = false,
                         waitForReady: Bool = false) async throws -> NativeMediaResource {
        var path = "/media/\(mediaID)/files/\(fileID)/url?purpose=\(purpose)"
        if inTrash { path += "&status=deleted" }
        var resource: NativeMediaResource = try await get(path)
        var retryDelay = 2
        while waitForReady && resource.url == nil && ["pending", "processing"].contains(resource.status) {
            try await Task.sleep(for: .seconds(retryDelay))
            retryDelay = min(15, retryDelay * 2)
            resource = try await get(path)
        }
        if let raw = resource.url {
            guard let url = AppConfiguration.httpsURL(raw), site.contains(url),
                  url.path == site.basePath + "api/cached-preview" else {
                throw UploadFailure(message: "家庭站点未返回服务器预览地址。")
            }
        }
        return resource
    }
    func updateProfile(id: Int, json: [String: Any]) async throws -> UploadProfile {
        guard canEdit else { throw NativeAPIError(status: 403, message: "此账号为只读账号。") }
        let (data, _) = try await send("/children/\(id)", method: "PUT", body: JSONSerialization.data(withJSONObject: json))
        invalidateCachedLists()
        return try JSONDecoder().decode(UploadProfile.self, from: data)
    }
    func updateOwnFamilyAvatar(profileID: Int, mediaID: Int?) async throws -> UploadProfile {
        let body = try JSONSerialization.data(withJSONObject: ["avatar_media_id": mediaID as Any? ?? NSNull()])
        let (data, _) = try await send("/children/\(profileID)/avatar", method: "PUT", body: body)
        invalidateCachedLists()
        return try JSONDecoder().decode(UploadProfile.self, from: data)
    }
    func changePassword(current: String, new: String) async throws {
        _ = try await send("/auth/password", method: "POST", body: JSONSerialization.data(withJSONObject: [
            "old_password": current, "new_password": new,
        ]))
        requireLogin(message: "密码已更新，请重新登录。")
    }
    func requireLogin(message: String) {
        expire()
        error = message
    }
    func updateAccountDetails(nickname: String, familyProfileID: Int?) {
        guard var updated = account else { return }
        updated.nickname = nickname
        updated.family_profile_id = familyProfileID
        accountRevision += 1
        account = updated
    }
    private func expire() {
        if let cacheScope { localCache.clear(scope: cacheScope) }
        cacheRevision += 1
        generation += 1
        account = nil; credential = nil
        error = "登录已失效，请重新登录后继续未完成任务。"
        do { try store.write(nil, site: site.url.absoluteString) }
        catch { self.error = friendly(error) }
    }
    func uploadAPI(ownerID: Int? = nil, avatarProfileID: Int? = nil, backgroundTransport: BackgroundUploadTransport? = nil) -> UploadAPI {
        UploadAPI(site: site, ownerID: ownerID, avatarProfileID: avatarProfileID, cookieProvider: { [weak self] in self?.cookies() ?? [] }, backgroundTransport: backgroundTransport, unauthorized: { [weak self] rejected in
            guard let self, let credential = self.credential,
                  rejected == "yearly_session=\(credential.value)" else { return }
            self.expire()
        })
    }
}
func friendly(_ error: Error) -> String {
    if error is CancellationError { return "操作已取消。" }
    if error is URLError { return "网络连接失败，请检查网络和站点地址后重试。" }
    return error.localizedDescription
}

// App cache files live outside backups and are separated by site and account.
final class NativeLocalCache: Sendable {
    private struct Entry: Codable {
        let expires: Date
        let data: Data
    }
    private let directory: URL
    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YearlyLocalCache-v1", isDirectory: true)
    }
    private func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func folder(_ scope: String, _ category: String) -> URL {
        directory.appendingPathComponent(digest(scope), isDirectory: true).appendingPathComponent(category, isDirectory: true)
    }
    func data(scope: String, key: String, category: String) -> Data? {
        let file = folder(scope, category).appendingPathComponent(digest(key))
        guard let raw = try? Data(contentsOf: file),
              let entry = try? PropertyListDecoder().decode(Entry.self, from: raw), entry.expires > Date() else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return entry.data
    }
    func insert(_ data: Data, scope: String, key: String, category: String, lifetime: TimeInterval) {
        let limit = category == "images" ? 128 * 1024 * 1024 : 4 * 1024 * 1024
        guard data.count < limit else { return }
        let folder = folder(scope, category)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let encoded = try? encoder.encode(Entry(expires: Date().addingTimeInterval(lifetime), data: data)) else { return }
        let file = folder.appendingPathComponent(digest(key))
        guard (try? encoded.write(to: file, options: .atomic)) != nil else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        let entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var size = entries.reduce(0) { $0 + $1.1 }
        for entry in entries where size > limit {
            try? FileManager.default.removeItem(at: entry.0)
            size -= entry.1
        }
    }
    func clear(scope: String, category: String? = nil) {
        let folder = category.map { self.folder(scope, $0) } ?? directory.appendingPathComponent(digest(scope), isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }
}
