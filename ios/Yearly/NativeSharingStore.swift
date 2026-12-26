import Foundation
import Combine

enum NativeDay {
    private static let formatter: DateFormatter = {
        let value = DateFormatter()
        value.calendar = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = .autoupdatingCurrent
        value.dateFormat = "yyyy-MM-dd"
        value.isLenient = false
        return value
    }()
    static func string(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ text: String) -> Date? {
        guard text.count == 10, let value = formatter.date(from: text), string(value) == text else { return nil }
        return value
    }
    static func following(_ date: Date) -> String {
        string(Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: date)!)
    }
}

struct NativeShare: Decodable, Identifiable {
    let id: Int
    let title: String
    let start_date: String
    let end_date: String
    let expires_at: String
    var revoked: Bool
    let expired: Bool
    let token: String?
    let scope: String?
    let batch_name: String?
    let selected_count: Int?
    let link_available: Bool?
    let can_copy: Bool?
    let visit_count: Int?
    let visitor_count: Int?
    let profile_ids: [Int]
    let has_avatar: Bool?
    let card_title: String?
    let card_description: String
    var displayTitle: String { card_title ?? (title.isEmpty ? "我们的家庭时光" : title) }
    var expiration: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: expires_at) ?? ISO8601DateFormatter().date(from: expires_at)
    }
    var usable: Bool { !revoked && !expired && (expiration ?? .distantPast) > Date() }
    func link(site: SiteOrigin, recoveredToken: String? = nil) -> URL? {
        guard usable, let token = recoveredToken ?? token, !token.isEmpty,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return URL(string: "share/" + token, relativeTo: site.url)?.absoluteURL
    }
}

struct NativeShareDraft: Hashable {
    let title: String
    let start: Date
    let end: Date
    var mediaIDs: [Int]? = nil
    var batchName: String? = nil
    var profileIDs: [Int] = []
    var previewRevision: String?

    func payload() throws -> [String: Any] {
        if let batchName, mediaIDs != nil || batchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || batchName.unicodeScalars.count > 255 {
            throw UploadFailure(message: "请选择一个已命名的批次。")
        }
        if let mediaIDs, mediaIDs.isEmpty || mediaIDs.count > 200 || mediaIDs.contains(where: { $0 <= 0 }) {
            throw UploadFailure(message: "请选择 1 至 200 项影像。")
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.unicodeScalars.count <= 120 else { throw UploadFailure(message: "分享标题最多 120 个字符。") }
        var payload: [String: Any] = ["title": title, "profile_ids": profileIDs]
        if let batchName { payload["batch_name"] = batchName }
        else if let mediaIDs { payload["media_ids"] = mediaIDs }
        else {
            let first = NativeDay.string(start), last = NativeDay.string(end)
            guard first <= last else { throw UploadFailure(message: "请检查起止日期。") }
            payload["start_date"] = first
            payload["end_date"] = last
        }
        return payload
    }
}

/// The preview API supplies two screens at a time. Only keep the current response,
/// even for a date range covering the entire library.
struct NativeGuestPage: Decodable {
    struct Entry: Decodable {
        struct ChildAge: Decodable { let name, age: String }
        let id: Int
        let kind, title: String
        let day, content, media_type: String?
        let thumbnail_file_id: Int?
        let child_ages: [ChildAge]?

        var typeName: String {
            if kind == "event" { return "日记" }
            switch media_type {
            case "video": return "视频"
            case "live_photo": return "实况照片"
            default: return "照片"
            }
        }
    }
    let media_count, event_count: Int
    let dynamic: Bool
    let revision: String
    let next_offset: Int?
    let items: [Entry]
    var total: Int { media_count + event_count }
}

struct NativeGuestPages {
    static let pageSize = 20
    struct Slot: Identifiable {
        let id: Int
        let entry: NativeGuestPage.Entry?
    }

    private(set) var response: NativeGuestPage
    private(set) var index: Int
    private let start: Int
    private let batchSize: Int
    var total: Int { response.total }
    var page: Int { index / Self.pageSize }
    var pageCount: Int { (total + Self.pageSize - 1) / Self.pageSize }
    var range: Range<Int> { range(for: page) }
    func range(for page: Int) -> Range<Int> {
        let first = page * Self.pageSize
        return first..<min(first + Self.pageSize, total)
    }
    func offset(for target: Int) -> Int { target / batchSize * batchSize }
    func slot(_ index: Int) -> Slot? {
        guard (0..<total).contains(index) else { return nil }
        return Slot(id: index, entry: response.items.indices.contains(index - start) ? response.items[index - start] : nil)
    }
    mutating func selectIfLoaded(_ target: Int) -> Bool {
        guard slot(target)?.entry != nil else { return false }
        index = target
        return true
    }

    init(_ response: NativeGuestPage, at target: Int = 0, replacing previous: Self? = nil) throws {
        if let previous, previous.response.revision != response.revision || previous.total != response.total {
            throw UploadFailure(message: "内容已有变化，请重新预览。")
        }
        guard response.total > 0 else {
            throw UploadFailure(message: "没有允许展示的内容，请返回调整分享范围。")
        }
        let size = previous?.batchSize ?? response.next_offset ?? response.total
        let offset = previous?.offset(for: target) ?? 0
        let end = offset + response.items.count
        guard !response.revision.isEmpty, size > 0, (offset..<end).contains(target),
              end == min(offset + size, response.total),
              response.next_offset == (end < response.total ? end : nil),
              end == response.total || size.isMultiple(of: Self.pageSize) else {
            throw UploadFailure(message: "分享预览不完整，请重新预览。")
        }
        self.response = response
        self.start = offset
        self.batchSize = size
        self.index = target
    }
}

struct NativeShareCardRound: Decodable {
    struct Option: Decodable {
        let title: String
        let description: String
    }
    let round_token: String
    let options: [Option]
}

struct NativeShareCardChoice {
    let roundToken: String
    let index: Int
    var payload: [String: Any] { ["round_token": roundToken, "index": index] }
}

@MainActor final class NativeSharingStore: ObservableObject {
    @Published private(set) var shares: [NativeShare] = []
    @Published private(set) var created: NativeShare?
    @Published private(set) var historyLoaded = false
    @Published private(set) var historyError = ""
    @Published private(set) var busy = false
    @Published private(set) var error = ""
    let session: NativeSession
    init(session: NativeSession) { self.session = session }
    func load() async {
        guard !busy, session.canEdit else { return }
        busy = true
        defer { busy = false }
        do {
            shares = try await session.get("/shares")
            historyLoaded = true
            historyError = ""
        } catch {
            if !Task.isCancelled { historyError = friendly(error) }
        }
    }
    func cardOptions(for draft: NativeShareDraft, previousRound: String?) async throws -> NativeShareCardRound {
        var payload = try draft.payload()
        payload["previous_round"] = previousRound
        return try await session.post("/shares/card-copy-options", json: payload, invalidatesLists: false)
    }

    func cardOptions(forCopyOf shareID: Int, previousRound: String?) async throws -> NativeShareCardRound {
        var payload: [String: Any] = [:]
        payload["previous_round"] = previousRound
        return try await session.post("/shares/\(shareID)/copy/card-copy-options", json: payload, invalidatesLists: false)
    }

    func create(_ draft: NativeShareDraft, hours: Int, cardCopy: NativeShareCardChoice? = nil) async {
        guard !busy else { return }
        guard (1...168).contains(hours) else { error = "有效期须为 1 至 168 小时。"; return }
        busy = true; error = ""
        defer { busy = false }
        do {
            var payload = try draft.payload()
            payload["hours"] = hours
            payload["preview_revision"] = draft.previewRevision
            payload["card_copy"] = cardCopy?.payload
            let result: NativeShare = try await session.post("/shares", json: payload)
            let batchMismatch = draft.batchName.map { result.scope != "batch" || result.batch_name != $0 } ?? false
            if Set(result.profile_ids) != Set(draft.profileIDs) || batchMismatch || draft.mediaIDs.map({
                result.scope != "selection" || result.selected_count != Set($0).count
            }) == true {
                try? await session.write("/shares/\(result.id)", method: "DELETE", json: [:])
                throw UploadFailure(message: "服务端返回的分享范围有误。请刷新记录检查撤销状态。")
            }
            created = result
            shares.insert(result, at: 0)
        } catch { self.error = friendly(error) }
    }
    func revoke(_ share: NativeShare) async {
        guard !busy else { return }
        busy = true; error = ""
        defer { busy = false }
        do {
            try await session.write("/shares/\(share.id)", method: "DELETE", json: [:])
            if let index = shares.firstIndex(where: { $0.id == share.id }) { shares[index].revoked = true }
            if created?.id == share.id { created?.revoked = true }
        } catch { self.error = friendly(error) }
    }

    func link(for share: NativeShare) async throws -> URL? {
        guard share.usable else { return nil }
        if let url = share.link(site: session.site) { return url }
        struct Link: Decodable { let token: String }
        let data: Link = try await session.get("/shares/\(share.id)/link")
        return share.link(site: session.site, recoveredToken: data.token)
    }

    func createCopy(of shareID: Int, hours: Int, previewRevision: String? = nil, cardCopy: NativeShareCardChoice? = nil) async {
        guard !busy, (1...168).contains(hours) else { return }
        busy = true; error = ""
        defer { busy = false }
        do {
            var payload: [String: Any] = ["hours": hours]
            payload["preview_revision"] = previewRevision
            payload["card_copy"] = cardCopy?.payload
            let result: NativeShare = try await session.post("/shares/\(shareID)/copy", json: payload)
            created = result
            shares.insert(result, at: 0)
        } catch { self.error = friendly(error) }
    }
}
