import Foundation

private final class MemoryCredentials: SessionCredentialStore {
    var values: [String: SessionCredential] = [:]
    func read(site: String) throws -> SessionCredential? { values[site] }
    func write(_ credential: SessionCredential?, site: String) throws { values[site] = credential }
}
private final class SessionHTTP: URLProtocol {
    private static let requestsLock = NSLock()
    static var requests: [URLRequest] = []
    static var role = "member"
    static var authorized = true
    static var secureCookie = true
    static var loginUnauthorized = false
    static var timelineFails = false
    static var olderTimelineFails = false
    static var olderMediaTitle = ""
    static var shareRevoked = false
    static var sharesFail = false
    static var lastShareBody: [String: Any] = [:]
    static var lastCardOptionsBody: [String: Any] = [:]
    static var ignoreSelection = false
    static var usersFail = false
    static var uploadersEmpty = false
    static var writeFailure: String?
    static var nickname = ""
    static var profilesJSON = "[]"
    static var profilesFail = false
    static var familyProfileID: Int?
    static func bodyData(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requestsLock.lock()
        Self.requests.append(request)
        Self.requestsLock.unlock()
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var body = "{}"
        switch request.url!.path {
        case "/yearly/api/auth/captcha":
            body = #"{"id":"synthetic-captcha","image":"data:image/png;base64,aGVsbG8=","piece":"data:image/png;base64,Y2FyZA==","width":320,"height":80,"piece_size":52}"#
        case "/yearly/api/auth/login":
            if Self.loginUnauthorized { status = 401; body = #"{"detail":"用户名或密码不正确"}"#; break }
            body = "{\"id\":1,\"role\":\"\(Self.role)\",\"username\":\"synthetic\",\"nickname\":\"\(Self.nickname)\",\"csrf_token\":\"test-csrf\"}"
            headers["Set-Cookie"] = "yearly_session=test-native-session; Max-Age=2592000; Path=/yearly/; HttpOnly; SameSite=Strict" + (Self.secureCookie ? "; Secure" : "")
        case "/yearly/api/auth/me":
            status = Self.authorized ? 200 : 401
            body = "{\"id\":1,\"role\":\"\(Self.role)\",\"username\":\"synthetic\",\"nickname\":\"\(Self.nickname)\",\"family_profile_id\":\(Self.familyProfileID.map(String.init) ?? "null"),\"csrf_token\":\"test-csrf\"}"
        case "/yearly/api/uploaders": body = Self.uploadersEmpty ? "[]" : "[{\"id\":1,\"username\":\"synthetic\",\"nickname\":\"\(Self.nickname)\"},{\"id\":2,\"username\":\"other\",\"nickname\":\"明月\"}]"
        case "/yearly/api/users":
            if Self.usersFail { status = 503; body = #"{"detail":"Synthetic failure"}"# }
            else if request.httpMethod == "POST" { body = #"{"id":3}"# }
            else {
                let profileID = Self.familyProfileID.map(String.init) ?? "null"
                body = #"[{"id":1,"username":"synthetic","role":"admin","active":true,"family_profile_id":\#(profileID)},{"id":2,"username":"other","role":"member","active":false}]"#
            }
        case "/yearly/api/users/1", "/yearly/api/users/2": body = #"{"ok":true}"#
        case "/yearly/api/audit-logs": body = #"{"items":[{"id":1,"actor_name":"synthetic","resource_type":"media","resource_id":"42","action":"update","created_at":"2026-11-09T07:00:00.123","changes":{"title":{"before":"old","after":"new"},"password":{"changed":true},"tags":{"before":[],"after":["family"]},"faces":{"before":[],"after":[{"face_id":21,"child_id":7,"ignored":false}]}}}],"total":1}"#
        case "/yearly/api/ai-search":
            headers["Content-Type"] = "text/event-stream"
            body = """
            event: stage
            data: {"stage":"matching"}

            event: result
            data: {"id":42,"media_type":"photo"}

            event: done
            data: {"item_ids":[42],"page":1,"page_size":20,"search_id":"sample","total":1,"indexed":1}


            """
        case "/yearly/api/children":
            if Self.profilesFail { status = 503; body = #"{"detail":"Synthetic profile failure"}"# }
            else { body = Self.profilesJSON }
        case "/yearly/api/children/1":
            body = #"{"id":1,"name":"家庭成员","nickname":"新昵称","profile_type":"person","birthday":"2020-01-03","avatar_media_id":42,"status":"archived"}"#
        case "/yearly/api/family/selection":
            let payload = try! JSONSerialization.jsonObject(with: Self.bodyData(request)) as! [String: [Int]]
            precondition(payload["ids"] == [43, 42, 44], "keep the caller's order and skip repeated IDs")
            body = #"{"items":[{"kind":"media","id":43,"media_type":"video","visit_count":0},{"kind":"media","id":42,"media_type":"live_photo","timeline_day":"2018-01-03","visit_count":9}]}"#
        case "/yearly/api/media/42":
            body = request.url?.query == "include_media_visits=true"
                ? #"{"id":42,"media_type":"live_photo","timeline_day":"2018-01-03","visit_count":9}"#
                : #"{"id":42,"media_type":"live_photo","timeline_day":"2018-01-03"}"#
        case "/yearly/api/media/7/visits": body = #"{"visit_count":4}"#
        case "/yearly/api/media/43": body = #"{"id":43,"media_type":"video"}"#
        case "/yearly/api/media/44": status = 404
        case "/yearly/api/media/42/files/1/url":
            body = #"{"url":"https://native.invalid/yearly/api/cached-preview?signature=test","status":"ready"}"#
        case "/yearly/api/shares/42/link": body = #"{"token":"saved_share_token"}"#
        case "/yearly/api/shares/card-copy-options", "/yearly/api/shares/42/copy/card-copy-options":
            Self.lastCardOptionsBody = (try? JSONSerialization.jsonObject(with: Self.bodyData(request))) as? [String: Any] ?? [:]
            let token = Self.lastCardOptionsBody["previous_round"] == nil ? "first-round" : "second-round"
            body = #"{"round_token":"\#(token)","options":[{"title":"在海边","description":"给大家发张照片。"},{"title":"海边时光","description":"一起看看海边的贝壳。"},{"title":"沙滩上的小路","description":"这边有贝壳排成的小路。"}]}"#
        case "/yearly/api/shares/42/copy":
            Self.lastShareBody = (try? JSONSerialization.jsonObject(with: Self.bodyData(request))) as? [String: Any] ?? [:]
            body = #"{"id":43,"title":"synthetic share","start_date":"2026-11-08","end_date":"2026-11-09","expires_at":"2099-01-01T12:00:00Z","revoked":false,"expired":false,"token":"copy_share_token","link_available":true,"can_copy":true,"profile_ids":[],"card_description":"给大家发张照片。"}"#
        case "/yearly/api/shares", "/yearly/api/shares/42":
            if Self.sharesFail { status = 503; break }
            if request.httpMethod == "DELETE" { Self.shareRevoked = true; break }
            if request.httpMethod == "POST" {
                Self.shareRevoked = false
                Self.lastShareBody = (try? JSONSerialization.jsonObject(with: Self.bodyData(request))) as? [String: Any] ?? [:]
            }
            let selected = Self.ignoreSelection ? nil : Self.lastShareBody["media_ids"] as? [Int]
            let batchName = Self.ignoreSelection ? nil : Self.lastShareBody["batch_name"] as? String
            var record: [String: Any] = [
                "id": 42, "title": "synthetic share", "start_date": "2026-11-08", "end_date": "2026-11-09",
                "expires_at": "2099-01-01T12:00:00.123456Z", "revoked": Self.shareRevoked, "expired": false,
                "profile_ids": Self.lastShareBody["profile_ids"] as? [Int] ?? [], "card_description": "默认文案"
            ]
            var response: Any = [record]
            if request.httpMethod == "POST" {
                record["scope"] = batchName != nil ? "batch" : selected == nil ? "date_range" : "selection"
                record["selected_count"] = selected.map { Set($0).count }
                record["batch_name"] = batchName
                record["token"] = "synthetic_share_token"
                if Self.lastShareBody["card_copy"] is [String: Any] {
                    record["card_title"] = "海边时光"
                    record["card_description"] = "一起看看海边的贝壳。"
                }
                response = record
            }
            body = String(decoding: try! JSONSerialization.data(withJSONObject: response), as: UTF8.self)
        case "/yearly/api/timeline":
            if request.url?.query?.contains("favorites_only=true") == true {
                body = #"{"items":[{"id":7,"kind":"media","is_favorite":true,"media_type":"photo"}],"total":1}"#
                break
            }
            if Self.timelineFails { status = 503; body = "{}"; break }
            let params = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let more = params.contains { $0.name == "cursor" }
            if more && Self.olderTimelineFails { status = 503; break }
            if params.contains(URLQueryItem(name: "batch_name", value: "day-ages")) {
                precondition(params.contains(URLQueryItem(name: "include_day_ages", value: "true")))
                body = more
                    ? #"{"items":[{"id":42,"kind":"media","timeline_day":"2026-12-24"}],"total":2,"split_day_ages":{"2026-12-24":[{"name":"小满","age":"3 岁"}]}}"#
                    : #"{"items":[{"id":41,"kind":"media","timeline_day":"2026-12-24"}],"total":2,"next_cursor":"older","split_day_ages":{"2026-12-24":[{"name":"小满","age":"3 岁"}]}}"#
                break
            }
            if params.contains(URLQueryItem(name: "anchor_day", value: "2020-01-03")) {
                if params.contains(URLQueryItem(name: "before", value: "true")) {
                    body = more
                        ? #"{"items":[{"id":4,"kind":"media","timeline_day":"2020-01-01"}],"total":4}"#
                        : #"{"items":[{"id":6,"kind":"media","timeline_day":"2020-01-02"}],"total":4,"previous_cursor":"before+cursor/=="}"#
                } else {
                    body = more
                        ? #"{"items":[{"id":8,"kind":"media","timeline_day":"2020-01-04"}],"total":4}"#
                        : #"{"items":[{"id":5,"kind":"media","timeline_day":"2020-01-03"}],"total":4,"next_cursor":"day+cursor/=="}"#
                }
                break
            }
            if params.contains(URLQueryItem(name: "anchor_media_id", value: "42")) {
                if params.contains(URLQueryItem(name: "before", value: "true")) {
                    body = more
                        ? #"{"items":[{"id":40,"kind":"media"}],"total":4,"previous_cursor":null}"#
                        : #"{"items":[{"id":41,"kind":"media"}],"total":4,"previous_cursor":"newer+cursor/=="}"#
                } else {
                    body = more
                        ? #"{"items":[{"id":43,"kind":"media"}],"total":4,"next_cursor":null}"#
                        : #"{"items":[{"id":42,"kind":"media"}],"total":4,"next_cursor":"older+cursor/=="}"#
                }
                break
            }
            body = more ? #"{"items":[{"id":7,"kind":"media","media_type":"live_photo","visit_count":3},{"id":8,"kind":"media","media_type":"video","timeline_day":"2026-11-07","visit_count":0}],"total":3,"next_cursor":null}"# : #"{"items":[{"id":7,"kind":"media","media_type":"live_photo","timeline_day":"2026-11-08","visit_count":3,"media_position":{"index":1,"total":2,"day_index":1,"day_total":1},"child_ids":[1,2],"files":[{"id":10,"file_role":"original","original_filename":"test.heic","mime_type":"image/heic","file_size":8},{"id":11,"file_role":"live_video","original_filename":"test.mov","mime_type":"video/quicktime","file_size":9}]},{"id":7,"kind":"event","content":"synthetic diary"}],"total":3,"next_cursor":"next+cursor/=="}"#
            if more && !Self.olderMediaTitle.isEmpty {
                body = body.replacingOccurrences(of: #""id":8,"#, with: #""id":8,"title":"\#(Self.olderMediaTitle)","#)
            }
        default: break
        }
        if request.url?.path == "/yearly/api/users/1", request.httpMethod == "PUT",
           let payload = try? JSONSerialization.jsonObject(with: Self.bodyData(request)) as? [String: Any] {
            if let nickname = payload["nickname"] as? String { Self.nickname = nickname }
            if let profile = payload["family_profile_id"] { Self.familyProfileID = profile as? Int }
            body = "{\"ok\":true,\"family_profile_id\":\(Self.familyProfileID.map(String.init) ?? "null")}"
        }
        if request.httpMethod != "GET", let failure = Self.writeFailure { status = 422; body = failure }
        if request.url!.path == "/yearly/api/timeline", request.url!.query?.contains("years_only=true") == true {
            body = #"{"years":[2026,2020]}"#
        }
        if request.url!.path == "/yearly/api/timeline", status == 200,
           request.url!.query?.contains("include_dates=true") == true {
            body.removeLast()
            body += #", "dates":["2020-01-03","2026-11-07","2026-11-08"]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
@main struct NativeSessionTests {
    private static func verifyGuestPreviewPages() throws {
        func batch(_ start: Int, total: Int = 123, revision: String = "first") -> NativeGuestPage {
            let end = min(total, start + 40)
            let items = (start..<end).map { index in
                NativeGuestPage.Entry(id: index + 1, kind: "media", title: "", day: nil,
                    content: nil, media_type: "photo", thumbnail_file_id: index + 1, child_ages: nil)
            }
            return NativeGuestPage(media_count: total, event_count: 0, dynamic: true, revision: revision,
                                   next_offset: end < total ? end : nil, items: items)
        }
        for total in [1, 19, 20, 21, 39, 40, 41, 123, 200, 2688] {
            var review = try NativeGuestPages(batch(0, total: total))
            var visited: [Int] = []
            for page in 0..<review.pageCount {
                let position = page * 20
                if !review.selectIfLoaded(position) {
                    let next = batch(review.offset(for: position), total: total)
                    review = try NativeGuestPages(next, at: position, replacing: review)
                }
                precondition(review.page == page && review.range.count <= 20)
                visited += review.range.compactMap { review.slot($0)?.entry?.id }
            }
            precondition(visited == Array(1...total))
        }
        let start = try NativeGuestPages(batch(0))
        precondition(start.offset(for: 122) == 120 && start.offset(for: 79) == 40)
        let last = try NativeGuestPages(batch(120), at: 122, replacing: start)
        precondition(last.range == 120..<123 && last.slot(123) == nil && last.slot(119)?.entry == nil)
        let back = try NativeGuestPages(batch(80), at: 119, replacing: last)
        precondition(back.slot(119)?.entry?.id == 120 && back.range == 100..<120)
        precondition((try? NativeGuestPages(batch(40, revision: "changed"), at: 40, replacing: start)) == nil)
        precondition((try? NativeGuestPages(batch(0, total: 0))) == nil)
    }

    @MainActor private static func verifyAlbumNavigation(_ session: NativeSession) throws {
        let source = NativeTimelineStore(session: session)
        source.setYear(2024)
        source.selected = [12]
        source.mediaType = "photo"
        let key = source.queryKey
        let share = source.shareScope()
        precondition(share.profiles == [12] && share.omitted == ["媒体类型"])
        precondition(share.start.map(NativeDay.string) == "2024-01-01" && share.end.map(NativeDay.string) == "2024-12-31")
        let available = try JSONDecoder().decode([UploadProfile].self, from: Data(#"""
        [{"id":7,"name":"小禾","nickname":"","profile_type":"child"},{"id":12,"name":"小满","nickname":"","profile_type":"child"}]
        """#.utf8))
        let selected = share.selection(from: available, batch: false)
        precondition(selected.ids == [12] && !selected.all && !selected.missing)
        let invalid = share.selection(from: [available[0]], batch: false)
        precondition(invalid.ids.isEmpty && !invalid.all && invalid.missing)
        precondition(NativeTimelineShareScope().selection(from: available, batch: false).ids == [7, 12])
        let rows = try JSONDecoder().decode([NativeTimelineItem].self, from: Data(#"""
        [
          {"id":10,"owner_id":2,"notice_id":100,"unread":true,"batch_name":"海边","uploaded_at":"2026-05-10T16:06:00"},
          {"id":9,"owner_id":2,"notice_id":99,"unread":false,"batch_name":"海边","uploaded_at":"2026-05-10T16:05:32.000"},
          {"id":8,"owner_id":2,"notice_id":98,"unread":true,"batch_name":"海边","uploaded_at":"2026-05-10T15:59:00"},
          {"id":7,"owner_id":2,"notice_id":97,"unread":true,"batch_name":"海边","uploaded_at":"2026-05-10T15:45:00"},
          {"id":6,"owner_id":2,"notice_id":96,"unread":true,"batch_name":"新的一天","uploaded_at":"2026-05-10T15:44:00"},
          {"id":5,"owner_id":3,"notice_id":95,"unread":true,"batch_name":"新的一天","uploaded_at":"2026-05-10T15:43:00"},
          {"id":4,"owner_id":3,"notice_id":94,"unread":true,"batch_name":"新的一天"}
        ]
        """#.utf8))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let groups = NativeUploadGroup.grouped(rows, calendar: calendar)
        precondition(groups.map(\.id) == [100, 98, 97, 96, 95, 94])
        precondition(groups[0].unread == 1 && groups[0].items.count == 2)
        precondition(groups.flatMap(\.items).map(\.id) == rows.map(\.id))
        var batches = rows
        let alert = try JSONDecoder().decode(NativeUploadAlert.self, from: Data(#"""
        {"batch_id":"e97be90e-1c0d-482d-87fe-38f2cebfd88f","uploader":"糖果的爸爸","last_id":100,"photos":30,"videos":0}
        """#.utf8))
        precondition(alert.caption == "糖果的爸爸上传了 30 张照片")
        batches[0].upload_batch_id = UUID()
        batches[1].upload_batch_id = alert.batch_id
        batches[2].upload_batch_id = alert.batch_id
        batches[1].upload_batch_total = 42
        batches[2].upload_batch_total = 42
        precondition(NativeUploadGroup.grouped(Array(batches[1...2]))[0].total == 42)
        precondition(NativeUploadGroup.grouped([batches[2]])[0].total == 42)
        precondition(NativeUploadGroup.grouped(batches, calendar: calendar).map(\.id) == [100, 99, 97, 96, 95, 94])
        let recent = NativeAlbumRoute.recent.makeStore(session: session)
        precondition(recent.usesUploadOrder && !recent.hasFilters)
        let saved = NativeAlbumRoute.favorites.makeStore(session: session)
        precondition(saved.favoritesOnly && !saved.usesUploadOrder)
        let profile = NativeAlbumRoute.profile(8, "小禾").makeStore(session: session)
        precondition(profile.selected == [8] && profile.year == nil)
        let result = NativeAlbumRoute.uploaded([9, 10, 9]).makeStore(session: session)
        precondition(result.uploadedMediaIDs == [9, 10])
        let archive = NativeAlbumRoute.archive(rows[0]).makeStore(session: session)
        precondition(archive.anchorMediaID == 10 && archive.isFocused)
        let day = NativeAlbumRoute.day("2024-08-09").makeStore(session: session)
        precondition(day.useDateRange && day.startDate == day.endDate && NativeDay.string(day.startDate) == "2024-08-09")
        precondition(source.queryKey == key && source.year == 2024 && source.selected == [12] && source.mediaType == "photo")
    }

    @MainActor static func main() async throws {
        try verifyGuestPreviewPages()
        for value in ["", "a", "has space", "invalid!", String(repeating: "a", count: 81)] {
            precondition(NativeAccountValidation.username(value) != nil)
        }
        for value in ["家人", "user.name@home-1", String(repeating: "a", count: 80)] {
            precondition(NativeAccountValidation.username(value) == nil)
        }
        for count in [0, 11, 257] { precondition(NativeAccountValidation.password(String(repeating: "a", count: count)) != nil) }
        for count in [12, 256] { precondition(NativeAccountValidation.password(String(repeating: "a", count: count)) == nil) }
        precondition(NativeAccountValidation.password("", optional: true) == nil)
        precondition(NativeAccountValidation.password("short", optional: true) != nil)
        precondition(NativeAccountValidation.password(String(repeating: "👩🏽", count: 6)) == nil, "length matches the API's Unicode code point count")
        let passwordFailure = #"{"detail":[{"type":"string_too_short","loc":["body","new_password"],"msg":"String should have at least 12 characters","input":"private-input-must-not-appear","ctx":{"min_length":12}}]}"#
        precondition(nativeResponseDetail(Data(passwordFailure.utf8)) == "新密码至少需要 12 个字符。")
        precondition(nativeResponseDetail(Data(#"{"detail":"当前密码不正确"}"#.utf8)) == "当前密码不正确")
        precondition(nativeResponseDetail(Data(#"{"detail":[{"type":"string_too_long","loc":["body","title"],"ctx":{"max_length":255}},{"type":"less_than_equal","loc":["body","latitude"],"ctx":{"le":90}}]}"#.utf8)) == "标题最多允许 255 个字符。\n纬度不能大于 90。")
        precondition(nativeResponseDetail(Data(#"{"detail":[{"type":"string_pattern_mismatch","loc":["body","username"]}]}"#.utf8))?.contains("用户名只能包含") == true)
        precondition(nativeResponseDetail(Data(#"{"detail":[{"type":"unknown","loc":["body","password"],"input":"private-input-must-not-appear"}]}"#.utf8)) == "密码不符合要求，请检查后重试。")
        precondition(nativeResponseDetail(Data("not json".utf8)) == nil)
        precondition(nativeResponseDetail(Data(#"{"detail":[]}"#.utf8)) == nil)
        var datedMedia = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(#"{"id":1,"timeline_day":"2026-10-01","taken_at_local":"2026-09-30T23:59:07"}"#.utf8))
        precondition(datedMedia.previewDateTime == "2026-09-30 23:59:07", "preview shows capture date and precise local time, independent of archive date")
        datedMedia.corrected_taken_at_local = "2026-10-02T00:00:00"
        precondition(datedMedia.previewDateTime == "2026-10-02 00:00:00", "a known midnight remains visible")
        datedMedia.time_unknown = true
        precondition(datedMedia.previewDateTime == "2026-10-01", "unknown capture time displays only the archive date")
        datedMedia.time_unknown = false; datedMedia.corrected_taken_at_local = nil; datedMedia.taken_at_local = nil
        precondition(datedMedia.previewDateTime == "2026-10-01", "no capture time must not invent midnight")
        let privacyMedia = try JSONDecoder().decode([NativeTimelineItem].self, from: Data("""
        [{"id":1,"admin_only":false},
         {"id":2,"admin_only":false,"link_share_allowed":false},
         {"id":3,"share_allowed":false},
         {"id":4,"batch_hidden":true},
         {"id":5,"admin_only":true,"share_allowed":true,"link_share_allowed":true},
         {"id":6,"admin_only":true,"link_share_allowed":false,"media_type":"video","duration_ms":83000},
         {"id":7,"batch_share_allowed":false}]
        """.utf8))
        precondition(privacyMedia.map(\.privacyRestriction) == [nil, .sharingBlocked, .adminOnly, .adminOnly, .adminOnly, .adminOnly, .sharingBlocked])
        precondition(privacyMedia.dropFirst().allSatisfy(\.sharingLocked), "either restriction blocks sharing")
        precondition(privacyMedia[5].mediaAccessibilityValue == "视频时长 1:23，仅管理员可见")
        func settings(_ raw: String) throws -> NativeCaptureSettings {
            let payload = Data(("{\"id\":1,\"metadata\":{\"raw_metadata\":" + raw + "}}").utf8)
            return try JSONDecoder().decode(NativeTimelineItem.self, from: payload).metadata!.raw_metadata!
        }
        let imageIO = try settings(#"{"original":{"ISOSpeedRatings":[80],"Orientation":6,"FNumber":1.6,"{Exif}":{"FocalLenIn35mmFilm":26,"ExposureBiasValue":0,"ExposureTime":0.02}},"live_video":{"ISO":400}}"#)
        precondition(imageIO.iso == 80 && imageIO.swapsPixelAxes && imageIO.aperture == 1.6)
        precondition(imageIO.equivalentFocalLength == 26 && imageIO.exposureBias == 0 && imageIO.exposureTime == 0.02)
        let web = try settings(#"{"original":{"ISO":125,"LensModel":"Example Lens","FocalLengthIn35mmFormat":35,"ExposureCompensation":-0.3,"Orientation":"Rotate 90 CW","ExifImageWidth":5712}}"#)
        precondition(web.iso == 125 && web.lens == "Example Lens" && web.equivalentFocalLength == 35 && web.exposureBias == -0.3 && web.swapsPixelAxes)
        let android = try settings(#"{"PhotographicSensitivity":"200","FocalLength":"45/10","ExposureTime":"1/250","FNumber":"n/a"}"#)
        precondition(android.iso == 200 && android.focalLength == 4.5 && android.exposureTime == 0.004 && android.aperture == nil)
        let missing = try settings(#"{"original":{"ISO":{},"FNumber":"1/0","ExposureTime":"NaN"},"live_video":{"ISO":400}}"#)
        precondition(missing.iso == nil && missing.aperture == nil && missing.exposureTime == nil)
        let mediaWithChildren = #"""
        {"id":2,"kind":"media","media_type":"photo","timeline_day":"2026-10-01","taken_at_local":"2025-05-01T23:59:07","children":[
          {"id":1,"profile_type":"child","name":"小满","nickname":"满满","age":"1 岁 2 个月"},
          {"id":2,"profile_type":"person","relationship":"孩子","name":"小禾","nickname":"","age":"出生当天"},
          {"id":3,"profile_type":"pet","name":"豆豆","nickname":"","age":"2 岁"},
          {"id":4,"profile_type":"person","name":"妈妈","nickname":"","age":"29 岁"},
          {"id":5,"profile_type":"child","name":"安安","nickname":"","age":null},
          {"id":6,"profile_type":"child","name":"冬冬","nickname":"","age":"1 岁","growth_enabled":false},
          {"id":7,"profile_type":"child","name":"月月","nickname":"","age":"  "}
        ]}
        """#
        var childMedia = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(mediaWithChildren.utf8))
        for mediaType in ["photo", "live_photo", "video"] {
            childMedia.media_type = mediaType
            precondition(childMedia.childAgeCaption == "满满 · 1 岁 2 个月\n小禾 · 出生当天")
            precondition(NativeDayAge.summarize([childMedia, childMedia]).map(\.caption) == ["满满 1岁2个月", "小禾 出生当天"])
        }
        let linkedMedia = childMedia
        let earlierJSON = mediaWithChildren.replacingOccurrences(of: "2025-05-01", with: "2025-04-29")
            .replacingOccurrences(of: "出生当天", with: "出生前")
        let earlier = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(earlierJSON.utf8))
        let ageRange = NativeDayAge.summarize([linkedMedia, earlier])
        precondition(ageRange.last?.caption == "小禾 出生前至出生当天")
        precondition(ageRange == NativeDayAge.summarize([earlier, linkedMedia]))
        let namesake = mediaWithChildren.replacingOccurrences(of: #""id":1,"profile_type""#, with: #""id":8,"profile_type""#)
        let otherChild = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(namesake.utf8))
        precondition(NativeDayAge.summarize([linkedMedia, otherChild]).count == 3)
        var unlinked = linkedMedia
        unlinked.time_unknown = true
        precondition(NativeDayAge.summarize([unlinked]).isEmpty)
        unlinked.time_unknown = false
        unlinked.kind = "event"
        precondition(NativeDayAge.summarize([unlinked]).isEmpty)
        childMedia.children = childMedia.children?.filter { $0.profile_type == "pet" }
        precondition(childMedia.childAgeCaption.isEmpty)
        precondition(datedMedia.childAgeCaption.isEmpty)
        let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("YearlyCacheTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        let disk = NativeLocalCache(directory: cacheDirectory)
        disk.insert(Data("[]".utf8), scope: "site-a|1", key: "page", category: "lists", lifetime: 300)
        let reopened = NativeLocalCache(directory: cacheDirectory)
        precondition(reopened.data(scope: "site-a|1", key: "page", category: "lists") == Data("[]".utf8), "empty results persist across cache instances")
        precondition(reopened.data(scope: "site-a|2", key: "page", category: "lists") == nil)
        precondition(reopened.data(scope: "site-b|1", key: "page", category: "lists") == nil)
        disk.insert(Data("expired".utf8), scope: "site-a|1", key: "old", category: "lists", lifetime: -1)
        precondition(reopened.data(scope: "site-a|1", key: "old", category: "lists") == nil)
        disk.clear(scope: "site-a|1")
        precondition(reopened.data(scope: "site-a|1", key: "page", category: "lists") == nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SessionHTTP.self]
        config.httpCookieStorage = nil
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let site = SiteOrigin("https://native.invalid/yearly/")!
        let store = MemoryCredentials()
        let session = NativeSession(site: site, store: store, transport: transport, cacheDirectory: cacheDirectory)
        await session.restore()
        precondition(!session.restoring && session.account == nil)
        let captcha = try await session.captcha()
        precondition(captcha.backgroundPNG == Data("hello".utf8) && captcha.piecePNG == Data("card".utf8))
        let loginStarted = Date()
        try await session.login(username: "SYNTHETIC", password: "synthetic-password", captcha: captcha, position: 580)
        let thumbnail = try await session.previewResource(mediaID: 42, fileID: 1, purpose: "thumbnail")
        precondition(thumbnail.url == "https://native.invalid/yearly/api/cached-preview?signature=test")
        precondition(SessionHTTP.requests.last?.url?.query == "purpose=thumbnail")
        let trashPreview = try await session.previewResource(mediaID: 42, fileID: 1, purpose: "preview", inTrash: true)
        precondition(trashPreview.url == thumbnail.url)
        precondition(SessionHTTP.requests.last?.url?.query == "purpose=preview&status=deleted")
        precondition(session.account?.id == 1 && session.canEdit)
        precondition(store.values.count == 1 && store.values[site.url.absoluteString]?.value == "test-native-session")
        let cookieExpiry = store.values[site.url.absoluteString]!.expires
        precondition(cookieExpiry >= loginStarted.addingTimeInterval(2_591_999) && cookieExpiry <= Date().addingTimeInterval(2_592_000))
        precondition(session.cookies().first?.path == "/yearly/" && session.cookies().first?.isSecure == true)
        let login = SessionHTTP.requests.first { $0.url?.path.hasSuffix("/auth/login") == true }!
        let loginBody = try JSONSerialization.jsonObject(with: SessionHTTP.bodyData(login)) as! [String: Any]
        precondition(loginBody["captcha_position"] as? Int == 580 && loginBody["captcha"] == nil)
        precondition(login.value(forHTTPHeaderField: "Origin") == "https://native.invalid")
        precondition(login.value(forHTTPHeaderField: "Cookie") == nil)
        try await session.write("/media/42", json: ["child_ids": [1, 2]])
        let write = SessionHTTP.requests.last!
        precondition(write.httpMethod == "PUT")
        precondition(write.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        precondition(write.value(forHTTPHeaderField: "Cookie") == "yearly_session=test-native-session")
        let swipeItems = (1...205).map { NativeTimelineItem(id: $0, kind: "media") }
        let addingSwipe = NativeTimelineSwipeRange(anchor: 3, initial: [swipeItems[0], swipeItems[3]])
        let added = addingSwipe.selection(through: 5, in: swipeItems)
        precondition(added?.items.map(\.id) == [1, 4, 3, 5], "slide adds items once and preserves earlier selections")
        precondition(addingSwipe.selection(through: 3, in: swipeItems)?.items.map(\.id) == [1, 4, 3], "turning back restores the starting selection outside the current range")
        let removingSwipe = NativeTimelineSwipeRange(anchor: 4, initial: added!.items)
        precondition(removingSwipe.selection(through: 2, in: swipeItems)?.items.map(\.id) == [1, 5], "starting on a selected item removes the range")
        precondition(removingSwipe.selection(through: 4, in: swipeItems)?.items.map(\.id) == [1, 3, 5])
        let capped = NativeTimelineSwipeRange(anchor: 205, initial: []).selection(through: 1, in: swipeItems)
        precondition(capped?.items.map(\.id) == Array((6...205).reversed()) && capped?.reachedLimit == true)
        precondition(addingSwipe.selection(through: 300, in: swipeItems) == nil)
        let calendarScale = NativeTimelineScale(days: ["2026-11-09", "2026-11-08", "2026-10-10"])
        precondition(calendarScale.ratio(for: "2026-11-09") == 0)
        precondition(calendarScale.ratio(for: "2026-10-10") == 1)
        precondition(calendarScale.ratio(for: "2026-11-08") == 0.5)
        precondition(calendarScale.nearest(to: 0.5) == "2026-11-08", "existing dates share the rail evenly")
        precondition(calendarScale.nearest(to: -1) == "2026-11-09" && calendarScale.nearest(to: 2) == "2026-10-10")
        precondition(calendarScale.markers(height: 440) == calendarScale.days, "nearby calendar dates remain separate nodes")
        let ascendingScale = NativeTimelineScale(days: Array(calendarScale.days.reversed()))
        precondition(ascendingScale.ratio(for: "2026-10-10") == 0 && ascendingScale.ratio(for: "2026-11-09") == 1)
        precondition(ascendingScale.nearest(to: 0.5) == "2026-11-08")
        let crossYearScale = NativeTimelineScale(days: ["2026-11-09", "2026-02-08", "2025-12-30", "2020-01-01"])
        precondition(crossYearScale.ratio(for: "2026-02-08") == 1.0 / 3)
        precondition(crossYearScale.ratio(for: "2025-12-30") == 2.0 / 3, "multi-year gaps do not create blank track")
        precondition(crossYearScale.markers(height: 440) == crossYearScale.days)
        for day in crossYearScale.days {
            precondition(crossYearScale.nearest(to: crossYearScale.ratio(for: day)) == day)
        }
        let dailyDates = (1...30).map { String(format: "2026-10-%02d", $0) }
        let dailyScale = NativeTimelineScale(days: dailyDates)
        precondition(calendarScale.labels(height: 292).map(\.title) == ["11月", "10月"])
        precondition(ascendingScale.labels(height: 292).map(\.id) == ["2026-10-10", "2026-11-08"])
        precondition(crossYearScale.labels(height: 292).map(\.title) == ["2026", "2025", "2020"])
        let years = ["2026-12-24", "2026-03-08", "2025-10-14", "2025-01-01", "2024-02-29"]
        let firstDays = ["2024-02-29", "2025-01-01", "2026-03-08"]
        for ordered in [years, Array(years.reversed())] {
            let scale = NativeTimelineScale(days: ordered)
            let labels = scale.labels(height: 292)
            precondition(labels.map(\.id).sorted() == firstDays)
            for label in labels {
                precondition(label.position == scale.ratio(for: label.id))
                precondition(scale.nearest(to: label.position) == label.id)
            }
        }
        let sparse = ["2025-12-31"] + dailyDates
        for ordered in [sparse, Array(sparse.reversed())] {
            let scale = NativeTimelineScale(days: ordered)
            precondition(scale.labels(height: 292).map(\.id).sorted() == ["2025-12-31", "2026-10-01"])
            for day in ordered { precondition(scale.nearest(to: scale.ratio(for: day)) == day) }
            precondition(scale.yearTarget(from: "2026-10-01") { $0 < "2026-10-03" } == "2026-10-03")
            precondition(scale.yearTarget(from: "2025-12-31") { _ in true } == "2025-12-31")
        }
        let dayLabels = dailyScale.labels(height: 292)
        precondition(dayLabels.first?.title == "01日" && dayLabels.last?.title == "30日")
        for (a, b) in zip(dayLabels, dayLabels.dropFirst()) {
            precondition((b.position - a.position) * 292 >= 40)
        }
        precondition(dailyScale.markers(height: 292, spacing: 10).count == 30)
        precondition(NativeTimelineScale(days: []).labels(height: 292).isEmpty)
        precondition(dailyScale.markers(height: 440).count <= 11)
        precondition(dailyScale.markers(height: 176).count < dailyScale.markers(height: 440).count)
        precondition(dailyScale.markers(height: 440).first == dailyDates.first && dailyScale.markers(height: 440).last == dailyDates.last)
        let dailyMarkers = dailyScale.markers(height: 440)
        for (previous, next) in zip(dailyMarkers, dailyMarkers.dropFirst()) {
            precondition((dailyScale.ratio(for: next) - dailyScale.ratio(for: previous)) * 440 >= 44, "date labels keep a readable gap")
        }
        precondition(dailyScale.nearest(to: dailyScale.ratio(for: "2026-10-15")) == "2026-10-15", "dragging reaches dates between visible markers")
        let oneDayScale = NativeTimelineScale(days: ["2026-11-09"])
        precondition(oneDayScale.markers(height: 440) == ["2026-11-09"] && oneDayScale.nearest(to: 1) == "2026-11-09")
        precondition(NativeTimelineScale(days: []).nearest(to: 0) == nil)
        precondition(NativeTimelineScale(days: ["日期未知"]).days.isEmpty)
        let timeline = NativeTimelineStore(session: session)
        try verifyAlbumNavigation(session)
        func profileFixture(_ count: Int) -> String {
            let rows = (1...count).map { index in
                ["id": index, "name": "示例成员\(index)", "nickname": "", "profile_type": index == 10 ? "pet" : "person"] as [String: Any]
            }
            return String(data: try! JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
        }
        SessionHTTP.profilesJSON = profileFixture(3)
        await timeline.loadProfiles()
        precondition(timeline.profiles.count == 3)
        SessionHTTP.profilesJSON = profileFixture(10)
        await timeline.loadProfiles()
        precondition(timeline.profiles.count == 3, "ordinary reads still reuse the profile cache")
        await timeline.loadProfiles(refresh: true)
        precondition(timeline.profiles.count == 10 && timeline.profiles.last?.profile_type == "pet", "explicit refresh discovers relatives and pets added by another client")
        let refreshedProfilesCount = SessionHTTP.requests.count
        await timeline.loadProfiles()
        precondition(timeline.profiles.count == 10 && SessionHTTP.requests.count == refreshedProfilesCount, "refresh replaces the cached list")
        SessionHTTP.profilesFail = true
        await timeline.loadProfiles(refresh: true)
        precondition(timeline.profiles.count == 10 && !timeline.profilesError.isEmpty, "failed refresh preserves the last successful profiles")
        SessionHTTP.profilesFail = false; SessionHTTP.profilesJSON = "[]"
        await timeline.loadProfiles(refresh: true)
        precondition(timeline.profiles.isEmpty && timeline.profilesError.isEmpty, "successful empty lists replace old profiles")
        let beforeDeniedDay = SessionHTTP.requests.count
        do { try await timeline.setDaySharing("2026-11-08", allowed: false); fatalError("member changed global day permissions") }
        catch { precondition(SessionHTTP.requests.count == beforeDeniedDay) }
        SessionHTTP.role = "admin"
        await session.restore()
        try await timeline.setDaySharing("2026-11-08", allowed: false)
        precondition(timeline.daySharing["2026-11-08"] == false)
        let dayUpdate = SessionHTTP.requests.last!
        precondition(dayUpdate.httpMethod == "PUT" && dayUpdate.url?.path == "/yearly/api/timeline/days/2026-11-08/sharing")
        let dayPayload = try JSONSerialization.jsonObject(with: SessionHTTP.bodyData(dayUpdate)) as? [String: Bool]
        precondition(dayPayload == ["share_allowed": false])
        SessionHTTP.role = "member"
        await session.restore()
        timeline.selected = [1, 2]
        await timeline.load()
        precondition(timeline.items.count == 2 && !timeline.loading && timeline.total == 3)
        precondition(timeline.items[0].primary?.id == 10 && timeline.items[0].motion?.id == 11)
        precondition(timeline.items[0].media_position?.total == 2 && timeline.items[0].media_position?.day_total == 1)
        precondition(timeline.visitCount(for: timeline.items[0]) == 3 && timeline.visitCount(for: timeline.items[1]) == nil)
        precondition(timeline.items[0].stableID != timeline.items[1].stableID)
        let firstLoadCount = SessionHTTP.requests.count
        let reopenedTimeline = NativeTimelineStore(session: session)
        reopenedTimeline.selected = [1, 2]
        await reopenedTimeline.load()
        precondition(SessionHTTP.requests.count == firstLoadCount && reopenedTimeline.items.count == 2, "recreating the list reuses persisted pages")
        try await session.write("/media/42", json: ["title": "updated"])
        await timeline.load()
        precondition(SessionHTTP.requests.count == firstLoadCount + 2, "a successful write invalidates cached pages")
        let loadedRequestCount = SessionHTTP.requests.count
        await timeline.loadIfNeeded()
        precondition(SessionHTTP.requests.count == loadedRequestCount, "tab switching reuses loaded timeline")
        session.uploadCompleted()
        precondition(timeline.needsLoad, "server-confirmed uploads invalidate the in-memory timeline")
        await timeline.loadIfNeeded()
        precondition(SessionHTTP.requests.count == loadedRequestCount + 1 && !timeline.needsLoad)
        let filterQuery = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(filterQuery.filter { $0.name == "child_id" }.compactMap(\.value) == ["1", "2"])
        precondition(filterQuery.contains(URLQueryItem(name: "media_positions", value: "true")))
        precondition(filterQuery.contains(URLQueryItem(name: "include_media_visits", value: "true")))
        await timeline.load(more: true)
        precondition(timeline.items.count == 3 && timeline.cursor == nil && !timeline.loading)
        precondition(timeline.items.first { $0.kind == "media" && $0.id == 8 }?.visit_count == 0)
        precondition(timeline.mediaPages(timeline.items).map(\.day) == ["2026-11-08", "2026-11-07"])
        var afterDeletion = NativeMediaPosition(index: 4, total: 5, day_index: 3, day_total: 4)
        afterDeletion.remove(NativeMediaPosition(index: 3, total: 5, day_index: 2, day_total: 4), sameDay: true)
        precondition(afterDeletion.index == 3 && afterDeletion.total == 4 && afterDeletion.day_index == 2 && afterDeletion.day_total == 3)
        let cursorQuery = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(cursorQuery.first { $0.name == "cursor" }?.value == "next+cursor/==")
        try await session.recordMediaVisit(7)
        let visit = SessionHTTP.requests.last!
        precondition(visit.httpMethod == "POST" && visit.url?.path == "/yearly/api/media/7/visits")
        precondition(visit.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        precondition(timeline.visitCount(for: timeline.items[0]) == 4 && timeline.visitCount(for: timeline.items[1]) == nil)
        precondition(timeline.items.count == 3 && !timeline.needsLoad, "recording a visit preserves the visible timeline")
        let beforeVisitRefresh = SessionHTTP.requests.count
        await reopenedTimeline.load()
        precondition(SessionHTTP.requests.count == beforeVisitRefresh + 1, "the persisted count is refreshed on the next timeline load")
        precondition(reopenedTimeline.visitCount(for: reopenedTimeline.items[0]) == 4, "an older response cannot lower a confirmed count")
        try await session.write("/media/8", json: ["title": "edited on page two"])
        SessionHTTP.olderMediaTitle = "edited on page two"
        let idsBeforeEdit = timeline.items.map(\.stableID)
        SessionHTTP.olderTimelineFails = true
        await timeline.reloadLoadedPages()
        precondition(timeline.items.map(\.stableID) == idsBeforeEdit && timeline.cursor == nil && !timeline.error.isEmpty,
                     "a later page failure keeps the whole previous window")
        SessionHTTP.olderTimelineFails = false
        await timeline.reloadLoadedPages()
        precondition(timeline.items.map(\.stableID) == idsBeforeEdit && timeline.items.last?.title == "edited on page two",
                     "saving an older item refreshes its data without dropping the page")
        precondition(timeline.cursor == nil && !timeline.needsLoad && timeline.error.isEmpty)
        SessionHTTP.olderMediaTitle = ""
        let beforeReset = SessionHTTP.requests.count
        timeline.resetForAccountChange()
        precondition(timeline.items.isEmpty && timeline.profiles.isEmpty && timeline.cursor == nil && timeline.total == 0)
        await timeline.loadIfNeeded()
        precondition(SessionHTTP.requests.count > beforeReset && timeline.items.count == 2, "resetting account filters requests their own cached query")
        await timeline.load(more: true)
        SessionHTTP.timelineFails = true
        await timeline.load(refresh: true)
        precondition(timeline.items.count == 3 && !timeline.error.isEmpty && !timeline.loading)
        SessionHTTP.timelineFails = false
        await timeline.load()
        precondition(timeline.cursor != nil)
        let previousRequestCount = SessionHTTP.requests.count
        timeline.selected = [7]
        await timeline.load(more: true)
        precondition(SessionHTTP.requests.count == previousRequestCount, "changed filters must not reuse a previous cursor")
        timeline.mediaType = "live_photo"
        timeline.restriction = .sharingBlocked
        timeline.ascending = true
        timeline.useDateRange = true
        timeline.startDate = NativeDay.date("2026-11-08")!
        timeline.endDate = NativeDay.date("2026-11-09")!
        await timeline.load()
        let filters = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(!filters.contains { $0.name == "q" }, "timeline no longer sends keyword search")
        precondition(filters.first { $0.name == "media_type" }?.value == "live_photo")
        precondition(filters.first { $0.name == "restriction" }?.value == "sharing_blocked")
        precondition(filters.first { $0.name == "order" }?.value == "asc")
        precondition(filters.first { $0.name == "start" }?.value == "2026-11-08T00:00:00")
        precondition(filters.first { $0.name == "end" }?.value == "2026-11-10T00:00:00")
        precondition(!filters.contains { $0.name == "cursor" })
        precondition(NativeDay.date("2026-02-30") == nil)
        precondition(NativeDay.following(NativeDay.date("2024-02-28")!) == "2024-02-29")
        timeline.resetFilters()
        precondition(!timeline.hasFilters)
        await timeline.load()
        precondition(timeline.railDays == ["2020-01-03", "2026-11-07", "2026-11-08"], "the rail includes dates outside the loaded page and follows ascending order")
        let batchName = "秋游 + 100% & 合照"
        timeline.batchName = batchName
        precondition(timeline.hasFilters && timeline.needsLoad)
        timeline.mediaType = "photo"
        timeline.selected = [2]
        await timeline.loadIfNeeded()
        timeline.loading = true
        timeline.jump(to: "2026-11-07")
        timeline.jump(to: "2020-01-03")
        precondition(timeline.anchorDay == "2020-01-03", "dragging during loading keeps the latest requested date")
        timeline.loading = false
        precondition(timeline.pendingAnchorDay == "2020-01-03" && timeline.displayedAnchorDay == nil)
        timeline.cancelDateJump()
        precondition(timeline.anchorDay == nil && timeline.hasLoadedQuery && timeline.pendingAnchorDay == nil)
        timeline.jump(to: "2020-01-03")
        let beforeDateJump = SessionHTTP.requests.count
        await timeline.loadIfNeeded()
        precondition(timeline.anchorDay == "2020-01-03" && timeline.items.map(\.id) == [6, 5],
                     "the initial date window shows the surrounding days in the selected order")
        precondition(timeline.cursor == "day+cursor/==" && timeline.hasNewer)
        timeline.jump(to: "2020-01-02")
        precondition(timeline.pendingAnchorDay == "2020-01-02" && timeline.displayedAnchorDay == "2020-01-03")
        timeline.cancelDateJump()
        precondition(timeline.anchorDay == "2020-01-03" && timeline.hasLoadedQuery && timeline.hasNewer)
        let jumpRequests = SessionHTTP.requests.dropFirst(beforeDateJump).map {
            URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)!.queryItems!
        }
        precondition(jumpRequests.count == 2)
        let before = URLQueryItem(name: "before", value: "true")
        let dates = URLQueryItem(name: "include_dates", value: "true")
        precondition(jumpRequests.contains { $0.contains(before) && !$0.contains(dates) })
        precondition(jumpRequests.contains { !$0.contains(before) && $0.contains(dates) })
        for params in jumpRequests {
            precondition(params.contains(URLQueryItem(name: "anchor_day", value: "2020-01-03")))
            precondition(params.contains(URLQueryItem(name: "media_type", value: "photo")))
            precondition(params.contains(URLQueryItem(name: "child_id", value: "2")))
            precondition(params.contains(URLQueryItem(name: "batch_name", value: batchName)))
        }
        await timeline.loadNewer()
        await timeline.load(more: true)
        precondition(timeline.items.map(\.id) == [4, 6, 5, 8] && !timeline.hasNewer && timeline.cursor == nil)
        let batchPageURL = SessionHTTP.requests.last!.url!
        let batchPageQuery = URLComponents(url: batchPageURL, resolvingAgainstBaseURL: false)!
        precondition(batchPageQuery.queryItems?.contains(URLQueryItem(name: "batch_name", value: batchName)) == true)
        precondition(batchPageQuery.percentEncodedQuery?.contains("%2B") == true && batchPageQuery.percentEncodedQuery?.contains("+") == false)
        timeline.batchName = "其他批次"
        precondition(timeline.anchorDay == nil, "changing the batch clears the date anchor")
        await timeline.loadIfNeeded()
        precondition(!timeline.archiveExpanded && !timeline.hasNewer)
        precondition(SessionHTTP.requests.last!.url!.query?.contains("anchor_day") == false)
        timeline.ascending = false
        precondition(timeline.railDays.first == "2026-11-08")
        timeline.resetFilters()
        precondition(timeline.batchName.isEmpty && !timeline.hasFilters)
        let reorderPair = try JSONDecoder().decode([NativeTimelineItem].self, from: Data(
            #"[{"id":10,"kind":"media","owner_id":1,"can_edit":true,"timeline_day":"2026-11-08"},{"id":11,"kind":"media","owner_id":1,"can_edit":true,"timeline_day":"2026-11-08"}]"#.utf8
        ))
        timeline.items = reorderPair
        var otherDay = reorderPair[1]
        otherDay.timeline_day = "2026-11-09"
        let beforeReorder = SessionHTTP.requests.count
        await timeline.reorder(reorderPair[0], relativeTo: otherDay)
        precondition(SessionHTTP.requests.count == beforeReorder, "dragging across days must not change archive dates")
        await timeline.reorder(reorderPair[0], relativeTo: reorderPair[1])
        let reorder = SessionHTTP.requests[beforeReorder]
        let reorderBody = try JSONSerialization.jsonObject(with: SessionHTTP.bodyData(reorder)) as? [String: Any]
        precondition(reorder.url?.path.hasSuffix("/media/reorder") == true && reorder.httpMethod == "POST")
        precondition(reorderBody?["target_id"] as? Int == 11 && reorderBody?["placement"] as? String == "after")
        timeline.mediaType = "video"
        let beforeUploadReview = SessionHTTP.requests.count
        timeline.focusOnUploads([43, 42, 42, 44])
        await timeline.loadIfNeeded()
        precondition(SessionHTTP.requests.dropFirst(beforeUploadReview).map { $0.url!.path } ==
                     ["/yearly/api/family/selection"])
        precondition(timeline.items.map(\.stableID) == ["media-43", "media-42"] && timeline.cursor == nil)
        precondition(timeline.items.map(\.day) == ["日期未知", "2018-01-03"])
        precondition(timeline.visitCount(for: timeline.items[1]) == 9)
        let beforeUploadRefresh = SessionHTTP.requests.count
        await timeline.load(refresh: true)
        precondition(SessionHTTP.requests.count == beforeUploadRefresh + 1, "refresh the focused upload details from the server")

        let burst = (1...9).map { NativeTimelineItem(id: $0, kind: "media", capture_stack: $0 <= 4 ? "one" : nil) }
        let cover = NativeCaptureStacks(burst, enabled: true, expanded: [], covers: ["one": 3])
        precondition(cover.visible.map(\.id) == [3,5,6,7,8,9] && cover.groups["one"]?.count == 4)
        precondition(NativeCaptureStacks(burst, enabled: true, expanded: ["one"], covers: [:]).visible.count == 9)
        precondition(NativeCaptureStacks(burst, enabled: false, expanded: [], covers: [:]).visible.count == 9)
        let yearTimeline = NativeTimelineStore(session: session)
        precondition(yearTimeline.year == nil)
        await yearTimeline.load(refresh: true)
        precondition(yearTimeline.availableYears == [2026, 2020], "the unfiltered date index lists every available year")
        yearTimeline.mediaType = "photo"
        yearTimeline.selected = [2]
        yearTimeline.uploaderID = 1
        yearTimeline.batchName = "旅行"
        yearTimeline.useDateRange = true
        yearTimeline.startDate = NativeDay.date("2025-11-01")!
        yearTimeline.endDate = NativeDay.date("2026-02-28")!
        yearTimeline.setYear(2026)
        await yearTimeline.load(refresh: true)
        let yearParams = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(yearParams.contains(URLQueryItem(name: "start", value: "2026-01-01T00:00:00")))
        precondition(yearParams.contains(URLQueryItem(name: "end", value: "2026-03-01T00:00:00")))
        precondition(yearParams.contains(URLQueryItem(name: "child_id", value: "2")))
        precondition(yearParams.contains(URLQueryItem(name: "owner_id", value: "1")))
        precondition(yearParams.contains(URLQueryItem(name: "media_type", value: "photo")))
        precondition(yearParams.contains(URLQueryItem(name: "batch_name", value: "旅行")))
        yearTimeline.setYear(2020)
        await yearTimeline.loadIfNeeded()
        let emptyWindow = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(emptyWindow.first { $0.name == "start" }?.value == emptyWindow.first { $0.name == "end" }?.value)
        precondition(yearTimeline.availableYears == [2026, 2020], "filtering does not narrow the year picker")
        yearTimeline.setYear(nil)
        await yearTimeline.load(refresh: true)
        let clearedYear = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(clearedYear.contains(URLQueryItem(name: "start", value: "2025-11-01T00:00:00")) && yearTimeline.selected == [2])
        yearTimeline.setUploadOrder(true)
        yearTimeline.setYear(2026)
        await yearTimeline.loadAvailableYears(refresh: true)
        let index = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(index.contains(URLQueryItem(name: "date_basis", value: "upload")))
        precondition(index.contains(URLQueryItem(name: "years_only", value: "true")))
        precondition(!index.contains { ["start", "end", "child_id", "media_type", "owner_id", "batch_name"].contains($0.name) })

        timeline.focusOnUploads([])
        precondition(!timeline.showingUploads && timeline.mediaType == "video")
        timeline.showDay("2018-01-03")
        await timeline.loadIfNeeded()
        let dayParams = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(dayParams.first { $0.name == "start" }?.value == "2018-01-03T00:00:00")
        precondition(dayParams.first { $0.name == "end" }?.value == "2018-01-04T00:00:00")
        timeline.showRecentUploads()
        await timeline.loadIfNeeded()
        let recentParams = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(recentParams.contains(URLQueryItem(name: "date_basis", value: "upload")))
        let uploaded = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(
            #"{"id":42,"kind":"media","timeline_day":"2018-01-03","uploaded_at":"2026-11-08T23:30:00.123"}"#.utf8
        ))
        precondition(uploaded.uploadDate != nil && timeline.groupDay(uploaded) != uploaded.day)
        let groupingStore = NativeTimelineStore(session: session)
        groupingStore.batchName = "day-ages"
        await groupingStore.load()
        precondition(groupingStore.items.first?.childAgeCaption.isEmpty == true)
        precondition(groupingStore.dayAges("2026-12-24").map(\.caption) == ["小满 3岁"])
        await groupingStore.load(more: true)
        precondition(groupingStore.items.count == 2 && groupingStore.dayAges("2026-12-24").count == 1)
        groupingStore.batchName = ""
        await groupingStore.load()
        precondition(groupingStore.dayAges("2026-12-24").isEmpty, "a new filter discards the previous day summary")
        groupingStore.items = Array(repeating: childMedia, count: 40)
        precondition(groupingStore.dayAges(linkedMedia.day).isEmpty)
        groupingStore.items.append(linkedMedia)
        precondition(groupingStore.dayAges(linkedMedia.day).count == 2, "also check the next page beyond the first nine")
        groupingStore.items[40].timeline_day = "2025-05-01"
        precondition(groupingStore.dayAges(linkedMedia.day).isEmpty && groupingStore.dayAges("2025-05-01").count == 2)
        groupingStore.items = [uploaded]
        precondition(groupingStore.groupedItems[uploaded.day]?.count == 1)
        groupingStore.items[0].timeline_day = "2019-02-03"
        precondition(groupingStore.groupedItems["2019-02-03"]?.count == 1 && groupingStore.groupedItems[uploaded.day] == nil,
                     "editing an item invalidates the cached day groups")
        groupingStore.showRecentUploads()
        groupingStore.items = [uploaded]
        precondition(groupingStore.groupedItems[groupingStore.groupDay(uploaded)]?.count == 1)
        groupingStore.locate(uploaded)
        groupingStore.items = [uploaded]
        precondition(groupingStore.groupedItems[uploaded.day]?.count == 1, "locating an archive switches cached grouping back from upload date")
        timeline.batchName = batchName
        let uploadCount = try await timeline.uploadDayTotal(timeline.groupDay(uploaded))
        precondition(uploadCount == 3)
        let uploadCountParams = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(uploadCountParams.contains(URLQueryItem(name: "date_basis", value: "upload")))
        precondition(uploadCountParams.contains(URLQueryItem(name: "batch_name", value: batchName)))
        precondition(uploadCountParams.contains(URLQueryItem(name: "page_size", value: "1")))
        precondition(uploadCountParams.contains { $0.name == "start" } && uploadCountParams.contains { $0.name == "end" })
        timeline.locate(uploaded)
        await timeline.loadIfNeeded()
        let anchorParams = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(anchorParams.contains(URLQueryItem(name: "anchor_media_id", value: "42")))
        precondition(!anchorParams.contains { $0.name == "date_basis" } && timeline.groupDay(uploaded) == uploaded.day)
        await timeline.expandArchive()
        precondition(timeline.anchorMediaID == 42 && timeline.items.map(\.id) == [41, 42])
        precondition(timeline.hasNewer && timeline.cursor == "older+cursor/==")
        await timeline.load(more: true)
        await timeline.loadNewer()
        precondition(timeline.items.map(\.id) == [40, 41, 42, 43] && !timeline.hasNewer && timeline.cursor == nil)
        await timeline.reloadLoadedPages()
        precondition(timeline.items.map(\.id) == [40, 41, 42, 43] && !timeline.hasNewer && timeline.cursor == nil,
                     "saving a file in the expanded archive refreshes both directions")
        timeline.locate(uploaded, expandingArchive: true)
        await timeline.loadIfNeeded()
        precondition(timeline.archiveExpanded && timeline.items.map(\.id) == [41, 42], "relocating after deletion keeps the complete timeline expanded and reloads newer memories")
        timeline.focusOnUploads([])
        await timeline.loadIfNeeded()
        precondition(!timeline.isFocused && timeline.anchorMediaID == nil && timeline.items.contains { $0.id == 7 }, "leaving an unavailable archive returns to the complete timeline")
        let updatedProfile = try await session.updateProfile(id: 1, json: ["nickname": "新昵称"])
        precondition(updatedProfile.nickname == "新昵称" && updatedProfile.avatar_media_id == 42 && updatedProfile.status == "archived")
        precondition(SessionHTTP.requests.last?.httpMethod == "PUT")
        let sharing = NativeSharingStore(session: session)
        await sharing.load()
        precondition(sharing.historyLoaded && sharing.historyError.isEmpty)
        precondition(sharing.shares.count == 1 && sharing.shares[0].token == nil)
        precondition(sharing.shares[0].link(site: site) == nil)
        let startDate = NativeDay.date("2026-11-08")!, endDate = NativeDay.date("2026-11-09")!
        let beforeInvalid = SessionHTTP.requests.count
        await sharing.create(.init(title: "Invalid", start: endDate, end: startDate), hours: 24)
        precondition(SessionHTTP.requests.count == beforeInvalid && sharing.created == nil)
        await sharing.create(.init(title: "Invalid", start: startDate, end: endDate), hours: 169)
        await sharing.create(.init(title: String(repeating: "长", count: 121), start: startDate, end: endDate), hours: 24)
        precondition(SessionHTTP.requests.count == beforeInvalid && sharing.error == "分享标题最多 120 个字符。")
        precondition(SessionHTTP.requests.count == beforeInvalid)
        await sharing.create(.init(title: "Family", start: startDate, end: endDate), hours: 24)
        precondition(sharing.created?.link(site: site)?.absoluteString == "https://native.invalid/yearly/share/synthetic_share_token")
        precondition(SessionHTTP.lastShareBody["card_copy"] == nil)
        let createShare = SessionHTTP.requests.last!
        precondition(createShare.httpMethod == "POST" && createShare.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        precondition(createShare.value(forHTTPHeaderField: "Origin") == "https://native.invalid")
        SessionHTTP.sharesFail = true
        await sharing.load()
        precondition(!sharing.historyError.isEmpty && sharing.error.isEmpty && !sharing.busy && !sharing.shares.isEmpty)
        SessionHTTP.sharesFail = false
        await sharing.revoke(sharing.created!)
        precondition(sharing.created?.link(site: site) == nil && sharing.created?.revoked == true)
        precondition(SessionHTTP.requests.last?.httpMethod == "DELETE")
        let selection = NativeSharingStore(session: session)
        let beforeEmpty = SessionHTTP.requests.count
        await selection.create(.init(title: "Empty", start: startDate, end: endDate, mediaIDs: []), hours: 24)
        precondition(SessionHTTP.requests.count == beforeEmpty && selection.created == nil)
        let draft = NativeShareDraft(title: "", start: endDate, end: startDate, mediaIDs: [7, 8], profileIDs: [1, 3])
        let round = try await selection.cardOptions(for: draft, previousRound: nil)
        precondition(round.options.count == 3 && selection.created == nil)
        precondition(SessionHTTP.requests.last?.timeoutInterval == 40)
        precondition(SessionHTTP.lastCardOptionsBody["media_ids"] as? [Int] == [7, 8])
        let retry = try await selection.cardOptions(for: draft, previousRound: round.round_token)
        precondition(SessionHTTP.lastCardOptionsBody["previous_round"] as? String == round.round_token && retry.round_token != round.round_token)
        await selection.create(draft, hours: 24, cardCopy: .init(roundToken: retry.round_token, index: 1))
        precondition(selection.created?.scope == "selection" && selection.created?.selected_count == 2)
        let choice = SessionHTTP.lastShareBody["card_copy"] as? [String: Any]
        precondition(choice?["round_token"] as? String == retry.round_token && choice?["index"] as? Int == 1)
        precondition(selection.created?.displayTitle == "海边时光" && selection.created?.card_description == "一起看看海边的贝壳。")
        precondition(SessionHTTP.lastShareBody["media_ids"] as? [Int] == [7, 8])
        precondition(SessionHTTP.lastShareBody["profile_ids"] as? [Int] == [1, 3])
        precondition(SessionHTTP.lastShareBody["start_date"] == nil && SessionHTTP.lastShareBody["end_date"] == nil)
        let batchShare = NativeSharingStore(session: session)
        await batchShare.create(.init(title: "Named batch", start: endDate, end: startDate,
                                      batchName: "野餐 + 100%", profileIDs: [3]), hours: 72)
        precondition(batchShare.created?.scope == "batch" && batchShare.created?.batch_name == "野餐 + 100%")
        precondition(SessionHTTP.lastShareBody["batch_name"] as? String == "野餐 + 100%")
        precondition(SessionHTTP.lastShareBody["hours"] as? Int == 72 && SessionHTTP.lastShareBody["profile_ids"] as? [Int] == [3])
        precondition(SessionHTTP.lastShareBody["media_ids"] == nil && SessionHTTP.lastShareBody["start_date"] == nil && SessionHTTP.lastShareBody["end_date"] == nil)
        SessionHTTP.ignoreSelection = true
        let incompatible = NativeSharingStore(session: session)
        await incompatible.create(.init(title: "Must not broaden", start: startDate, end: endDate, mediaIDs: [7]), hours: 24)
        precondition(incompatible.created == nil && !incompatible.error.isEmpty && SessionHTTP.shareRevoked)
        await incompatible.create(.init(title: "Must keep batch scope", start: startDate, end: endDate, batchName: "野餐"), hours: 24)
        precondition(incompatible.created == nil && !incompatible.error.isEmpty && SessionHTTP.shareRevoked)
        SessionHTTP.ignoreSelection = false
        let unsafe = try JSONDecoder().decode(NativeShare.self, from: Data(#"{"id":1,"title":"","start_date":"2026-11-08","end_date":"2026-11-09","expires_at":"2099-01-01T00:00:00Z","expired":false,"revoked":false,"token":"../../outside?secret","profile_ids":[],"card_description":"默认文案"}"#.utf8))
        precondition(unsafe.link(site: site) == nil)
        let savedShare = try JSONDecoder().decode(NativeShare.self, from: Data(#"{"id":42,"title":"","start_date":"2026-11-08","end_date":"2026-11-09","expires_at":"2099-01-01T00:00:00Z","expired":false,"revoked":false,"link_available":true,"profile_ids":[],"card_description":"默认文案"}"#.utf8))
        let savedURL = try await sharing.link(for: savedShare)
        precondition(savedURL?.absoluteString == "https://native.invalid/yearly/share/saved_share_token")
        let copyRound = try await sharing.cardOptions(forCopyOf: savedShare.id, previousRound: nil)
        precondition(copyRound.options.count == 3)
        await sharing.createCopy(of: savedShare.id, hours: 18, cardCopy: .init(roundToken: copyRound.round_token, index: 0))
        precondition(sharing.created?.link(site: site)?.absoluteString == "https://native.invalid/yearly/share/copy_share_token")
        let copyChoice = SessionHTTP.lastShareBody["card_copy"] as? [String: Any]
        precondition(copyChoice?["round_token"] as? String == copyRound.round_token && copyChoice?["index"] as? Int == 0)
        let expiredLink = try JSONDecoder().decode(NativeShare.self, from: Data(#"{"id":1,"title":"","start_date":"2026-11-08","end_date":"2026-11-09","expires_at":"2020-01-01T00:00:00Z","expired":false,"revoked":false,"token":"synthetic_expired","profile_ids":[],"card_description":"默认文案"}"#.utf8))
        precondition(expiredLink.link(site: site) == nil && !expiredLink.usable)
        let own = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(#"{"id":9,"owner_id":1,"can_edit":true}"#.utf8))
        let locked = try JSONDecoder().decode(NativeTimelineItem.self, from: Data(#"{"id":10,"owner_id":2,"can_edit":false}"#.utf8))
        precondition(own.editable(by: session.account) && !locked.editable(by: session.account))
        precondition(!locked.editable(by: nil))
        let beforeLockedReorder = SessionHTTP.requests.count
        await timeline.reorder(own, relativeTo: locked)
        precondition(SessionHTTP.requests.count == beforeLockedReorder)
        await timeline.loadUploaders()
        precondition(timeline.uploaders.map(\.id) == [1, 2])
        let uploadersCached = SessionHTTP.requests.count
        await timeline.loadUploaders()
        precondition(SessionHTTP.requests.count == uploadersCached, "uploader cache hit")
        try await session.write("/media/42", json: ["title": "cache invalidation"])
        await timeline.loadUploaders()
        precondition(SessionHTTP.requests.count == uploadersCached + 2, "write invalidates uploader list")
        SessionHTTP.uploadersEmpty = true
        await timeline.loadUploaders(refresh: true)
        precondition(timeline.uploaders.isEmpty)
        let emptyUploaderCached = SessionHTTP.requests.count
        await timeline.loadUploaders()
        precondition(SessionHTTP.requests.count == emptyUploaderCached, "empty uploader result is cached")
        SessionHTTP.uploadersEmpty = false
        await timeline.loadUploaders(refresh: true)
        timeline.focusOnUploads([])
        timeline.resetFilters()
        timeline.uploaderID = 2
        precondition(timeline.hasFilters)
        await timeline.load(refresh: true)
        precondition(SessionHTTP.requests.last?.url?.query?.contains("owner_id=2") == true)
        precondition(SessionHTTP.requests.last?.url?.query?.contains("cursor=") == false)
        timeline.resetFilters()
        precondition(timeline.uploaderID == nil && !timeline.hasFilters)
        let logs: NativeAuditPage = try await session.get("/audit-logs?resource_type=media&resource_id=42")
        precondition(logs.items[0].changes["title"]?.before?.display == "old")
        precondition(logs.items[0].changes["password"]?.changed == true)
        precondition(logs.items[0].changes["tags"]?.after?.display == "[family]")
        precondition(logs.items[0].changes["faces"]?.after?.display.contains("child_id = 7") == true, "face confirmations preserve the released audit change contract")
        precondition(!NativeAuditLabels.time(logs.items[0].created_at).isEmpty)
        try await session.write("/faces/media/42/analyze", method: "POST", json: [:])
        precondition(SessionHTTP.requests.last?.timeoutInterval == 180, "face video analysis can outlast the normal metadata timeout")
        let accounts = NativeAccountsStore(session: session)
        let beforeAccounts = SessionHTTP.requests.count
        do { try await accounts.save(existing: nil, username: "new", password: "synthetic-password", role: "admin", active: true, familyProfileID: nil); fatalError("member created account") }
        catch { precondition(SessionHTTP.requests.count == beforeAccounts) }
        SessionHTTP.role = "admin"
        await session.restore()
        precondition(locked.editable(by: session.account), "administrator can edit all content")
        await accounts.load()
        precondition(accounts.users.count == 2)
        let displayUser = try JSONDecoder().decode(NativeManagedUser.self, from: Data(#"{"id":4,"username":"family-login","nickname":"小禾爸爸","role":"member","active":true}"#.utf8))
        precondition(displayUser.displayName == "小禾爸爸" && accounts.users[0].displayName == "synthetic")
        try await accounts.save(existing: accounts.users[0], username: "synthetic", nickname: "  青禾  ", password: "", role: "admin", active: true, familyProfileID: 21)
        precondition(session.account?.id == 1 && session.account?.displayName == "青禾" && !store.values.isEmpty, "nickname updates the current session without signing out")
        precondition(timeline.familyProfileID == 21 && session.account?.family_profile_id == 21)
        timeline.selected = [21, 7]
        await timeline.load(refresh: true)
        let profileQuery = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(profileQuery.filter { $0.name == "child_id" }.compactMap(\.value) == ["7", "21"])
        let selectedQueryKey = timeline.queryKey
        let selectedWindow = timeline.items.map(\.stableID)
        SessionHTTP.familyProfileID = 22
        try await session.refreshAccount()
        precondition(timeline.familyProfileID == 22 && timeline.selected == [21, 7]
                     && timeline.queryKey == selectedQueryKey && timeline.items.map(\.stableID) == selectedWindow,
                     "relinking the account updates the marker without replacing the explicit profile selection")
        timeline.resetFilters()
        precondition(timeline.selected.isEmpty && !timeline.hasFilters)
        await timeline.loadUploaders()
        precondition(timeline.uploaders[0].displayName == "青禾" && timeline.uploaders[1].displayName == "明月", "nickname write invalidates cached uploader names")
        try await accounts.save(existing: accounts.users[0], username: "synthetic", nickname: "", password: "", role: "admin", active: true, familyProfileID: nil)
        precondition(session.account?.displayName == "synthetic", "clearing nickname falls back to the login username")
        precondition(timeline.familyProfileID == nil, "unlinking the account removes its current-profile marker")
        let cleared = SessionHTTP.requests.last { $0.url?.path == "/yearly/api/users/1" }!
        let clearedBody = try JSONSerialization.jsonObject(with: SessionHTTP.bodyData(cleared)) as? [String: Any]
        precondition(clearedBody?["nickname"] as? String == "")
        let other = accounts.users[1]
        try await accounts.save(existing: other, username: "renamed", password: "", role: "member", active: true, familyProfileID: nil)
        let accountEdit = SessionHTTP.requests.last { $0.url?.path == "/yearly/api/users/2" }!
        let accountEditBody = try JSONSerialization.jsonObject(with: SessionHTTP.bodyData(accountEdit)) as! [String: Any]
        precondition(accountEditBody["password"] is NSNull && accountEditBody["active"] as? Bool == true)
        try await accounts.save(existing: nil, username: "new", password: "synthetic-password", role: "member", active: true, familyProfileID: nil)
        precondition(SessionHTTP.requests.contains { $0.url?.path == "/yearly/api/users" && $0.httpMethod == "POST" })
        SessionHTTP.usersFail = true
        await accounts.load()
        precondition(!accounts.error.isEmpty && accounts.users.count == 2 && !accounts.loading)
        SessionHTTP.usersFail = false
        SessionHTTP.writeFailure = passwordFailure
        do { try await session.changePassword(current: "synthetic-current", new: "synthetic-new-password"); fatalError("validation must fail") }
        catch { precondition(friendly(error) == "新密码至少需要 12 个字符。" && session.account != nil && !store.values.isEmpty) }
        SessionHTTP.writeFailure = #"{"detail":[{"type":"string_too_long","loc":["body","title"],"ctx":{"max_length":255}}]}"#
        do { try await session.write("/media/42", json: ["title": "synthetic"]); fatalError("validation must fail") }
        catch { precondition(friendly(error) == "标题最多允许 255 个字符。") }
        SessionHTTP.writeFailure = nil
        try await session.changePassword(current: "synthetic-password", new: "synthetic-new-password")
        precondition(session.account == nil && store.values.isEmpty, "changing password removes local and persisted session")
        try await session.login(username: "synthetic", password: "synthetic-new-password", captcha: captcha, position: 580)
        let selfAccount = accounts.users[0]
        try await accounts.save(existing: selfAccount, username: "renamed-admin", password: "", role: "admin", active: true, familyProfileID: nil)
        precondition(session.account == nil && store.values.isEmpty, "editing current credentials requires login")
        SessionHTTP.role = "member"
        try await session.login(username: "synthetic", password: "synthetic-new-password", captcha: captcha, position: 580)
        let restored = NativeSession(site: site, store: store, transport: transport, cacheDirectory: cacheDirectory)
        await restored.restore()
        precondition(restored.account?.id == 1)
        let otherSite = NativeSession(site: SiteOrigin("https://native.invalid/other/")!, store: store, transport: transport, cacheDirectory: cacheDirectory)
        await otherSite.restore()
        precondition(otherSite.account == nil && otherSite.cookies().isEmpty)
        try await restored.logout()
        precondition(restored.cookies().isEmpty && restored.account == nil && store.values.isEmpty)
        let reopenedLogin = NativeSession(site: site, store: store, transport: transport)
        let logout = SessionHTTP.requests.last!
        precondition(logout.value(forHTTPHeaderField: "Origin") == "https://native.invalid")
        precondition(logout.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        SessionHTTP.loginUnauthorized = true
        do {
            try await reopenedLogin.login(username: "synthetic", password: "synthetic-new-password", captcha: captcha, position: 580)
            fatalError("rejected password accepted")
        } catch let failure as NativeAPIError {
            precondition(failure.status == 401 && reopenedLogin.account == nil && store.values.isEmpty)
        }
        SessionHTTP.loginUnauthorized = false
        try await reopenedLogin.login(username: "synthetic", password: "synthetic-password", captcha: captcha, position: 580)
        precondition(reopenedLogin.account != nil && store.values.count == 1)
        try await reopenedLogin.logout()
        SessionHTTP.role = "viewer"
        try await session.login(username: "synthetic", password: "synthetic-password", captcha: captcha, position: 580)
        precondition(!session.canEdit)
        try await session.recordMediaVisit(7)
        let favorites = NativeTimelineStore(session: session, favoritesOnly: true)
        await favorites.load(refresh: true)
        precondition(favorites.total == 1 && favorites.items.first?.is_favorite == true)
        let normal = NativeTimelineStore(session: session)
        normal.items = [NativeTimelineItem(id: 7, kind: "event"), NativeTimelineItem(id: 7, kind: "media", is_favorite: true)]
        SessionHTTP.writeFailure = #"{"detail":"影像不可用"}"#
        do {
            try await session.setFavorite(7, to: false)
            fatalError("failed removal changed favorites")
        } catch let error as NativeAPIError { precondition(error.status == 422) }
        precondition(favorites.items[0].is_favorite == true && !favorites.needsLoad)
        SessionHTTP.writeFailure = nil
        try await session.setFavorite(7, to: false)
        let removal = SessionHTTP.requests.last!
        precondition(removal.httpMethod == "DELETE" && removal.url?.path == "/yearly/api/media/7/favorite")
        precondition(removal.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        precondition(normal.items[0].is_favorite == nil && normal.items[1].is_favorite == false)
        precondition(favorites.needsLoad)
        try await session.setFavorite(7, to: true)
        precondition(SessionHTTP.requests.last?.httpMethod == "PUT" && normal.items[1].is_favorite == true)
        var stages = [String](), streamed = [Int]()
        let (searchCompletion, searchItems) = try await session.searchMemories(["query": "海边玩沙"],
            onStage: { stages.append($0) }, onResult: { (item: NativeTimelineItem) in streamed.append(item.id) })
        let aiResult = NativeSearchPage(searchCompletion, items: searchItems)
        precondition(stages == ["matching"] && streamed == [42])
        precondition(aiResult.items.first?.id == 42)
        var unified = NativeSearchFeed()
        var literal = aiResult.items[0]
        literal.kind = "media"
        var diary = literal
        diary.kind = "event"
        var timed = aiResult.items[0]
        timed.search_hit_seconds = 2.5
        let another = NativeTimelineItem(id: 43)
        unified.insert([literal, diary], scene: false)
        unified.insert([another, timed], scene: true)
        unified.insert([literal, diary], scene: false)
        precondition(unified.items.map(\.stableID) == ["media-42", "event-42", "media-43"])
        precondition(unified.items[0].search_hit_seconds == 2.5)
        unified.insert([another], scene: false)
        unified.finishScenes([timed])
        unified.insert([another], scene: false)
        precondition(unified.items.map(\.stableID) == ["media-42", "event-42"])
        unified.remove(diary)
        unified.insert([another], scene: true)
        precondition(unified.items.map(\.id) == [42, 43])
        let aiRequest = SessionHTTP.requests.last!
        precondition(aiRequest.httpMethod == "POST" && aiRequest.timeoutInterval == 150)
        precondition(aiRequest.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        precondition(aiRequest.value(forHTTPHeaderField: "X-CSRF-Token") == "test-csrf")
        precondition(aiRequest.value(forHTTPHeaderField: "Origin") == "https://native.invalid")
        func searchPage(_ ids: ClosedRange<Int>, page: Int, total: Int) -> NativeSearchPage {
            NativeSearchPage(items: ids.map { NativeTimelineItem(id: $0) }, search_id: "sample", page: page, total: total,
                             page_size: 20, indexed: nil, filters: nil)
        }
        var searchResults = NativeSearchResults(query: "多多", firstPage: searchPage(1...20, page: 1, total: 25))
        precondition(searchResults.items.map(\.id) == Array(1...20) && searchResults.nextPage == 2)
        searchResults.append(searchPage(21...25, page: 2, total: 25))
        precondition(searchResults.items.map(\.id) == Array(1...25) && searchResults.nextPage == nil)
        searchResults.append(searchPage(21...27, page: 2, total: 27))
        precondition(searchResults.items.map(\.id) == Array(1...27))

        searchResults = NativeSearchResults(query: "多多", firstPage: searchPage(1...20, page: 1, total: 41))
        searchResults.remove(2)
        searchResults.append(searchPage(3...21, page: 1, total: 40))
        precondition(searchResults.items.map(\.id) == [1] + Array(3...21) && searchResults.nextPage == 2,
                     "refreshing the last loaded page fills the gap from deletion without duplicating existing results")
        searchResults.append(searchPage(22...41, page: 2, total: 40))
        searchResults.append(searchPage(22...41, page: 2, total: 40))
        precondition(searchResults.items.map(\.id) == [1] + Array(3...41) && searchResults.nextPage == nil,
                     "refreshing an already loaded page preserves rank and unique identities")
        let searchTimeline = NativeTimelineStore(session: session)
        searchTimeline.showRecentUploads()
        searchTimeline.selected = [7]
        searchTimeline.uploaderID = 2
        searchTimeline.mediaType = "video"
        searchTimeline.useDateRange = true
        searchTimeline.locate(aiResult.items[0])
        await searchTimeline.loadIfNeeded()
        let searchLocation = URLComponents(url: SessionHTTP.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(searchLocation.contains(URLQueryItem(name: "anchor_media_id", value: "42")))
        precondition(!searchLocation.contains { ["q", "child_id", "owner_id", "media_type", "start", "end", "date_basis"].contains($0.name) },
                     "a read-only search result can open its archive without stale timeline filters hiding it")
        let count = SessionHTTP.requests.count
        do { try await session.write("/media/42", json: [:]); fatalError("viewer cannot write") }
        catch { precondition(SessionHTTP.requests.count == count) }
        let readOnlySharing = NativeSharingStore(session: session)
        let beforeShare = SessionHTTP.requests.count
        await readOnlySharing.create(.init(title: "Denied", start: startDate, end: endDate), hours: 24)
        precondition(SessionHTTP.requests.count == beforeShare && readOnlySharing.created == nil && !readOnlySharing.error.isEmpty)
        SessionHTTP.authorized = false
        let expired = NativeSession(site: site, store: store, transport: transport, cacheDirectory: cacheDirectory)
        await expired.restore()
        precondition(expired.account == nil && store.values.isEmpty)
        SessionHTTP.secureCookie = false
        do { try await expired.login(username: "different", password: "synthetic-password", captcha: captcha, position: 580); fatalError("insecure cookie accepted") }
        catch { precondition(expired.account == nil && store.values.isEmpty) }
        print("Native session mocks passed: captcha, login, Keychain boundary, app-path isolation, CSRF, role, expiry, logout, native semantic search and timeline date/type/order, account management/session invalidation, ownership, audit values, uploader filter/cache, share create/revoke/scope/role/expiry, HTTPS Cookie requirements; no live network.")
    }
}
