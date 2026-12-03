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
    let card_copy_generated: Bool?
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
    func create(title: String, start: Date, end: Date, hours: Int, mediaIDs: [Int]? = nil,
                batchName: String? = nil, profileIDs: [Int] = [], generateCardCopy: Bool = false) async {
        guard !busy else { return }
        if let batchName, mediaIDs != nil || batchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || batchName.unicodeScalars.count > 255 {
            error = "请选择一个已命名的批次。"; return
        }
        if let mediaIDs, mediaIDs.isEmpty || mediaIDs.count > 200 || mediaIDs.contains(where: { $0 <= 0 }) {
            error = "请选择 1 至 200 项影像。"; return
        }
        guard (mediaIDs != nil || batchName != nil || NativeDay.string(start) <= NativeDay.string(end)), (1...168).contains(hours) else {
            error = "请检查起止日期和有效期（1 至 168 小时）。"; return
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.unicodeScalars.count <= 120 else { error = "分享标题最多 120 个字符。"; return }
        busy = true; error = ""
        defer { busy = false }
        do {
            var payload: [String: Any] = ["title": title, "hours": hours, "profile_ids": profileIDs]
            if generateCardCopy { payload["generate_card_copy"] = true }
            if let batchName { payload["batch_name"] = batchName }
            else if let mediaIDs { payload["media_ids"] = mediaIDs }
            else { payload["start_date"] = NativeDay.string(start); payload["end_date"] = NativeDay.string(end) }
            let result: NativeShare = try await session.post("/shares", json: payload)
            let batchMismatch = batchName.map { result.scope != "batch" || result.batch_name != $0 } ?? false
            if Set(result.profile_ids) != Set(profileIDs) || batchMismatch || mediaIDs.map({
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

    func createCopy(of share: NativeShare, hours: Int, generateCardCopy: Bool = false) async {
        guard !busy, (1...168).contains(hours) else { return }
        busy = true; error = ""
        defer { busy = false }
        do {
            var payload: [String: Any] = ["hours": hours]
            if generateCardCopy { payload["generate_card_copy"] = true }
            let result: NativeShare = try await session.post("/shares/\(share.id)/copy", json: payload)
            created = result
            shares.insert(result, at: 0)
        } catch { self.error = friendly(error) }
    }
}
