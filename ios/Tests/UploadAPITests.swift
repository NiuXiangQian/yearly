import Foundation

// Intercepts every URL; these tests cannot send any request to an actual server.
private final class MockHTTP: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static var role = "member"
    static var authenticated = true
    static var invalidUpload = false
    static var permissionRouteAvailable = true
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let role = Self.role, authenticated = Self.authenticated
        Self.lock.unlock()
        var status = 200, headers = ["Content-Type": "application/json"], body = "{}"
        switch request.url!.path {
        case "/yearly/api/auth/me":
            status = authenticated ? 200 : 401
            body = "{\"id\":1,\"role\":\"\(role)\",\"csrf_token\":\"synthetic-csrf\"}"
        case "/yearly/api/uploads":
            if request.httpMethod == "GET" {
                body = "[]"
            } else if Self.invalidUpload {
                status = 422
                body = #"{"detail":[{"type":"string_too_long","loc":["body","batch_name"],"ctx":{"max_length":255},"input":"private-input-must-not-appear"}]}"#
            } else { body = "{\"media_id\":42,\"duplicate\":true,\"tasks\":[]}" }
        case "/yearly/api/uploads/with-permissions":
            status = Self.permissionRouteAvailable ? 200 : 405
            body = "{\"media_id\":43,\"tasks\":[] }"
        case "/expired-part": status = 403
        case "/yearly/api/uploads/test-task/sign":
            let server = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains {
                $0.name == "via" && $0.value == "server"
            } == true
            let target = server ? "https://yearly.invalid/yearly/api/upload-parts/test-task/1?signature=test" : "https://oss.invalid/part"
            body = "{\"url\":\"\(target)\"}"
        case "/yearly/api/upload-parts/test-task/1": status = 204; body = ""
        default: break
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
    static func reset(role: String = "member", authenticated: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        requests = []; self.role = role; self.authenticated = authenticated
    }
    static func captured() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
}

@main struct UploadAPITests {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHTTP.self]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let site = SiteOrigin("https://yearly.invalid/yearly")!
        let cookie = HTTPCookie(properties: [.name: "yearly_session", .value: "synthetic-session", .domain: "yearly.invalid", .path: "/yearly/", .secure: "TRUE"])!
        let wrong = HTTPCookie(properties: [.name: "yearly_session", .value: "wrong-site-session", .domain: "elsewhere.invalid", .path: "/yearly/", .secure: "TRUE"])!
        let rootCookie = HTTPCookie(properties: [.name: "yearly_session", .value: "root-session", .domain: "yearly.invalid", .path: "/", .secure: "TRUE"])!
        var rejectedCookies: [String] = []
        let api = UploadAPI(site: site, ownerID: 1, cookieProvider: { [wrong, rootCookie, cookie] }, session: session, unauthorized: { rejectedCookies.append($0) })
        let key = UUID()
        let result = try await api.create(body: Data("{}".utf8), key: key)
        precondition(result.duplicate == true && result.media_id == 42)
        let requests = MockHTTP.captured()
        precondition(requests.map { $0.url!.path } == ["/yearly/api/auth/me", "/yearly/api/uploads"])
        let create = requests.last!
        precondition(create.value(forHTTPHeaderField: "Cookie") == "yearly_session=synthetic-session")
        precondition(create.value(forHTTPHeaderField: "Origin") == "https://yearly.invalid")
        precondition(create.value(forHTTPHeaderField: "X-CSRF-Token") == "synthetic-csrf")
        precondition(create.value(forHTTPHeaderField: "Idempotency-Key") == key.uuidString.lowercased())
        let restrictedBody = Data(#"{"share_allowed":false,"link_share_allowed":false}"#.utf8)
        let restricted = try await api.create(body: restrictedBody, key: key, withPermissions: true)
        precondition(restricted.media_id == 43 && MockHTTP.captured().last?.url?.path == "/yearly/api/uploads/with-permissions")
        MockHTTP.reset()
        MockHTTP.permissionRouteAvailable = false
        do {
            _ = try await api.create(body: restrictedBody, key: key, withPermissions: true)
            fatalError("a restricted upload must fail if the route is unavailable")
        } catch is UploadFailure {
            precondition(MockHTTP.captured().map { $0.url!.path } == ["/yearly/api/auth/me", "/yearly/api/uploads/with-permissions"])
        }
        MockHTTP.permissionRouteAvailable = true
        let payload = Data("synthetic-original".utf8)
        MockHTTP.invalidUpload = true
        do { _ = try await api.create(body: Data("{}".utf8), key: UUID()); fatalError("invalid upload accepted") }
        catch let error as UploadHTTPError { precondition(error.status == 422 && error.localizedDescription == "批次名称最多允许 255 个字符。") }
        MockHTTP.invalidUpload = false
        var progress: [Int64?] = []
        let report: @MainActor (Int64?) -> Void = { bytes in
            if let bytes { precondition(bytes >= 0 && bytes <= payload.count) }
            progress.append(bytes)
        }
        try await api.put(payload, to: URL(string: "https://oss.invalid/part")!, progress: report)
        precondition(progress.first == 0 && progress.last == Int64(payload.count))
        let put = MockHTTP.captured().last!
        precondition(put.httpMethod == "PUT")
        for header in ["Cookie", "Origin", "Authorization", "X-CSRF-Token", "Idempotency-Key"] {
            precondition(put.value(forHTTPHeaderField: header) == nil)
        }
        let routeKey = MediaTransferRoute.uploadKey
        let savedRoute = UserDefaults.standard.object(forKey: routeKey)
        defer { UserDefaults.standard.set(savedRoute, forKey: routeKey) }
        let task = RemoteUpload(id: "test-task", media_id: 42, sha256: "hash", file_size: Int64(payload.count),
                                file_role: "original", part_size: 1024, status: "uploading")
        UserDefaults.standard.set(MediaTransferRoute.oss.rawValue, forKey: routeKey)
        let directURL = try await api.sign(task, number: 1)
        precondition(directURL.host == "oss.invalid" && MockHTTP.captured().last?.url?.query == "number=1&via=oss")
        UserDefaults.standard.removeObject(forKey: routeKey)
        let serverURL = try await api.sign(task, number: 1)
        precondition(serverURL.host == "yearly.invalid")
        try await api.put(payload, to: serverURL, progress: report)
        let serverPut = MockHTTP.captured().last!
        precondition(serverPut.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        for header in ["Cookie", "Origin", "Authorization", "X-CSRF-Token"] {
            precondition(serverPut.value(forHTTPHeaderField: header) == nil)
        }
        progress.removeAll()
        do {
            try await api.put(payload, to: URL(string: "https://oss.invalid/expired-part")!, progress: report)
            fatalError("Expired PUT must fail")
        } catch let error as UploadHTTPError {
            precondition(error.status == 403 && progress.first == 0 && progress.last == .some(nil),
                         "failed PUT clears uncommitted progress")
        }
        for (role, authenticated) in [("viewer", true), ("member", false)] {
            MockHTTP.reset(role: role, authenticated: authenticated)
            do { _ = try await api.create(body: Data("{}".utf8), key: key); fatalError("Must reject before create") }
            catch { precondition(!MockHTTP.captured().contains { $0.httpMethod == "POST" }) }
        }
        precondition(rejectedCookies == ["yearly_session=synthetic-session"])
        MockHTTP.reset()
        let switched = UploadAPI(site: site, ownerID: 2, cookieProvider: { [cookie] }, session: session)
        do { _ = try await switched.create(body: Data("{}".utf8), key: key); fatalError("Must reject changed account") }
        catch { precondition(MockHTTP.captured().count == 1) }
        MockHTTP.reset()
        let noCookie = UploadAPI(site: site, ownerID: 1, cookieProvider: { [wrong] }, session: session)
        do { _ = try await noCookie.create(body: Data("{}".utf8), key: key); fatalError("Must reject wrong-origin cookie") }
        catch { precondition(MockHTTP.captured().isEmpty) }
        print("Passed native HTTP mock checks: Cookie/CSRF/Origin, OSS credential isolation, role/session/account checks, current idempotent upload contract.")
    }
}
