import Foundation
import Combine

struct NativeMediaMetadata: Decodable {
    let parser_name: String?
    let parser_version: String?
    let parse_status: String?
    let raw_metadata: NativeCaptureSettings?
}

struct NativeCaptureSettings: Decodable {
    let lens: String?
    let iso: Double?
    let focalLength: Double?
    let equivalentFocalLength: Double?
    let aperture: Double?
    let exposureBias: Double?
    let exposureTime: Double?
    let swapsPixelAxes: Bool
    let photographicStyle: String?
    let appleStyle: [String: Double]?

    private enum Key: String, CodingKey {
        case original, exif = "{Exif}", lens = "LensModel", videoLens = "com.apple.quicktime.camera.lens_model"
        case iso = "ISO", isoRatings = "ISOSpeedRatings", sensitivity = "PhotographicSensitivity"
        case focal = "FocalLength", film = "FocalLenIn35mmFilm", equivalent = "FocalLengthIn35mmFormat"
        case aperture = "FNumber", bias = "ExposureBiasValue", compensation = "ExposureCompensation"
        case exposure = "ExposureTime", orientation = "Orientation"
        case photographicStyle = "PhotographicStyle", videoStyle = "com.refblogs.yearly.photographic-style"
        case xmp = "XMP", exportedStyle = "yearly:PhotographicStyle", cameraProfile = "CameraProfile", xmpProfile = "crs:CameraProfile"
        case makerApple = "{MakerApple}", semanticStyle = "64"
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: Key.self)
        // iOS and web group by resource. Android records the original's tags directly.
        let original = (try? raw.nestedContainer(keyedBy: Key.self, forKey: .original)) ?? raw
        let exif = try? original.nestedContainer(keyedBy: Key.self, forKey: .exif)
        let sources = [original, exif].compactMap { $0 }

        func number(_ keys: Key...) -> Double? {
            for source in sources {
                for key in keys where source.contains(key) {
                    if let value = try? source.decode(Double.self, forKey: key) { return value }
                    if key == .isoRatings, let values = try? source.decode([Double].self, forKey: key),
                       let first = values.first { return first }
                    guard let text = try? source.decode(String.self, forKey: key) else { continue }
                    if let value = Double(text), value.isFinite { return value }
                    let parts = text.split(separator: "/")
                    if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]),
                       d != 0, (n / d).isFinite { return n / d }
                }
            }
            return nil
        }
        lens = sources.lazy.compactMap { try? $0.decode(String.self, forKey: .lens) }.first
            ?? (try? original.decode(String.self, forKey: .videoLens))
        iso = number(.iso, .isoRatings, .sensitivity)
        focalLength = number(.focal)
        equivalentFocalLength = number(.film, .equivalent)
        aperture = number(.aperture)
        exposureBias = number(.bias, .compensation)
        exposureTime = number(.exposure)
        if let orientation = number(.orientation) {
            swapsPixelAxes = (5...8).contains(orientation)
        } else {
            // The web uploader stores exifr's translated orientation alongside encoded pixel dimensions.
            let orientation = (try? original.decode(String.self, forKey: .orientation))?.lowercased() ?? ""
            swapsPixelAxes = orientation.hasSuffix("rotate 90 cw") || orientation.hasSuffix("rotate 270 cw")
        }
        let maker = try? original.nestedContainer(keyedBy: Key.self, forKey: .makerApple)
        let style = try? maker?.decode([String: Double].self, forKey: .semanticStyle)
        appleStyle = style
        let xmp = try? original.nestedContainer(keyedBy: Key.self, forKey: .xmp)
        let presets: [Double: String] = [1: "标准", 2: "鲜明", 3: "高对比度", 4: "暖色", 5: "冷色"]
        photographicStyle = [
            try? original.decode(String.self, forKey: .photographicStyle),
            try? original.decode(String.self, forKey: .videoStyle),
            try? xmp?.decode(String.self, forKey: .exportedStyle),
            style?["_3"].flatMap { presets[$0] },
            try? xmp?.decode(String.self, forKey: .xmpProfile),
            try? original.decode(String.self, forKey: .cameraProfile),
        ].compactMap { $0 }.first { !$0.isEmpty }
    }
}
struct NativeMediaPosition: Decodable {
    var index: Int
    var total: Int
    var day_index: Int
    var day_total: Int

    mutating func remove(_ deleted: Self, sameDay: Bool) {
        total -= 1
        if index > deleted.index { index -= 1 }
        if sameDay {
            day_total -= 1
            if day_index > deleted.day_index { day_index -= 1 }
        }
    }
}
struct NativeSelectedMedia: Decodable { let items: [NativeTimelineItem] }
struct NativeTimelineItem: Decodable, Identifiable {
    let id: Int
    var can_edit: Bool?
    var owner_id: Int?
    var created_by: Int?
    var owner_name: String?
    var updated_by_name: String?
    var updated_at: String?
    func editable(by account: UploadAccount?) -> Bool {
        account?.canEdit(ownerID: owner_id ?? created_by, allowed: can_edit) ?? false
    }
    var kind: String?
    var title: String?
    var batch_name: String?
    var media_type: String?
    var timeline_day: String?
    var timeline_date: String?
    var uploaded_at: String?
    var notice_id: Int?
    var upload_batch_id: UUID?
    var upload_batch_total: Int?
    var unread: Bool?
    var diary_id: Int?
    var diary_title: String?
    var diary_excerpt: String?
    var search_hit_seconds: Double?
    var capture_stack: String?
    var thumbnail_file_id: Int?
    var taken_at_local: String?
    var taken_offset_minutes: Int?
    var time_source: String?
    var width: Int?
    var height: Int?
    var duration_ms: Int?
    var visit_count: Int?
    var is_favorite: Bool?
    var is_pinned: Bool?
    var device_make: String?
    var device_model: String?
    var metadata: NativeMediaMetadata?
    var start_at: String?
    var end_at: String?
    var content: String?
    var cover_media_id: Int?
    var media_ids: [Int]?
    var remark: String?
    var location_name: String?
    var capture_location: String?
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    var corrected_taken_at_local: String?
    var corrected_offset_minutes: Int?
    var time_unknown: Bool?
    var share_allowed: Bool?
    var link_share_allowed: Bool?
    var batch_hidden: Bool?
    var batch_share_allowed: Bool?
    var admin_only: Bool?
    var privacyRestriction: NativeMediaRestriction? {
        if admin_only == true || share_allowed == false || batch_hidden == true { return .adminOnly }
        if link_share_allowed == false || batch_share_allowed == false { return .sharingBlocked }
        return nil
    }
    var sharingLocked: Bool { privacyRestriction != nil }
    var mediaAccessibilityValue: String {
        [videoDuration.map { "视频时长 \($0)" }, privacyRestriction?.label, is_favorite == true ? "已收藏" : nil].compactMap { $0 }.joined(separator: "，")
    }
    var tags: [String]?
    var folder_id: Int?
    var files: [NativeMediaFile]?
    var children: [UploadProfile]?
    var child_ids: [Int]?
    var media_position: NativeMediaPosition?
    var stableID: String { "\(kind ?? "media")-\(id)" }
    var label: String { [title, batch_name].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "珍藏的瞬间" }
    var videoDuration: String? {
        guard media_type == "video", let duration_ms else { return nil }
        return Duration.milliseconds(duration_ms)
            .formatted(.time(pattern: duration_ms >= 3_600_000 ? .hourMinuteSecond : .minuteSecond))
    }
    fileprivate var childAges: [(Int, NativeDayAge)] {
        guard (kind ?? "media") == "media", time_unknown != true else { return [] }
        return (children ?? []).compactMap { child in
            guard child.isChild, child.growth_enabled != false, child.status != "deleted",
                  let age = child.age?.trimmingCharacters(in: .whitespacesAndNewlines), !age.isEmpty else { return nil }
            let nickname = child.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            return (child.id, NativeDayAge(name: nickname.isEmpty ? child.name : nickname, age: age))
        }
    }
    var childAgeCaption: String {
        childAges.map { "\($0.1.name) · \($0.1.age)" }.joined(separator: "\n")
    }
    var day: String { String((timeline_day ?? timeline_date ?? taken_at_local ?? start_at ?? "日期未知").prefix(10)) }
    var previewDateTime: String {
        if time_unknown != true, let capture = corrected_taken_at_local ?? taken_at_local,
           capture.count >= 19 {
            // Capture timestamps are local wall-clock values, not UTC instants.
            return String(capture.prefix(19)).replacingOccurrences(of: "T", with: " ")
        }
        return day
    }
    var uploadDate: Date? {
        guard let uploaded_at else { return nil }
        let utc = uploaded_at + "Z" // The server stores upload timestamps as UTC without a suffix.
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(utc))
            ?? (try? Date.ISO8601FormatStyle().parse(utc))
    }
    var primary: NativeMediaFile? { files?.first { $0.file_role == "original" } }
    var motion: NativeMediaFile? { files?.first { $0.file_role == "live_video" } }
}

/// A date header describes the original exposures, even when the archive or upload day differs.
struct NativeDayAge: Decodable, Equatable {
    let name: String
    let age: String

    var caption: String { name + " " + age.replacingOccurrences(of: " ", with: "") }

    static func summarize(_ items: [NativeTimelineItem]) -> [Self] {
        typealias Sample = (day: Substring, value: Self)
        var periods: [Int: (first: Sample, last: Sample)] = [:]
        for item in items {
            guard let capture = item.taken_at_local else { continue }
            for (id, child) in item.childAges {
                let sample = (capture.prefix(10), child)
                guard var period = periods[id] else {
                    periods[id] = (sample, sample)
                    continue
                }
                if sample.0 < period.first.day { period.first = sample }
                if sample.0 > period.last.day { period.last = sample }
                periods[id] = period
            }
        }
        return periods.keys.sorted().compactMap { id in
            guard let period = periods[id] else { return nil }
            let first = period.first.value, last = period.last.value
            return first.age == last.age ? first : Self(name: first.name, age: first.age + "至" + last.age)
        }
    }
}

struct NativeTimelinePage: Decodable {
    let items: [NativeTimelineItem]
    let total: Int
    let next_cursor: String?
    let previous_cursor: String?
    let day_sharing: [String: Bool]?
    let split_day_ages: [String: [NativeDayAge]]?
    let dates: [String]?
}

struct NativeTimelineSwipeRange {
    static let limit = 200

    let anchor: Int
    let initial: [NativeTimelineItem]
    var endpoint: Int?
    var reachedLimit = false

    func selection(through id: Int, in items: [NativeTimelineItem]) -> (items: [NativeTimelineItem], reachedLimit: Bool)? {
        guard let start = items.firstIndex(where: { $0.id == anchor }),
              let end = items.firstIndex(where: { $0.id == id }) else { return nil }
        let range = items[min(start, end)...max(start, end)]
        let initialIDs = Set(initial.map(\.id))
        if initialIDs.contains(anchor) {
            let removed = Set(range.map(\.id))
            return (initial.filter { !removed.contains($0.id) }, false)
        }

        let additions = range.filter { !initialIDs.contains($0.id) }
        let remaining = max(0, Self.limit - initial.count)
        let added = start <= end ? Array(additions.prefix(remaining)) : Array(additions.reversed().prefix(remaining))
        return (initial + added, additions.count > remaining)
    }
}

struct NativeUploader: Decodable, Identifiable {
    let id: Int
    let username: String
    var nickname: String? = nil
    var displayName: String { if let nickname, !nickname.isEmpty { return nickname }; return username }
}

// Existing dates fill the rail, independent of calendar gaps and photos per day.
struct NativeTimelineScale {
    let days: [String]
    private let positions: [Double]
    private let ratios: [String: Double]

    init(days: [String]) {
        self.days = days.filter { day in
            (try? Date.ISO8601FormatStyle().parse(day + "T00:00:00Z")) != nil
        }
        positions = Self.trackPositions(self.days)
        ratios = Dictionary(zip(self.days, positions), uniquingKeysWith: { first, _ in first })
    }

    // If a sparse year would lose its label, give each year a section
    // and distribute its dates within it. Never insert empty calendar days.
    private static func trackPositions(_ days: [String]) -> [Double] {
        let span = max(1, days.count - 1)
        var positions = days.indices.map { Double($0) / Double(span) }
        guard let first = days.first, let last = days.last, first.prefix(4) != last.prefix(4) else { return positions }
        let ascending = first < last
        var starts = days.indices.filter { i in
            let earlier = ascending ? i - 1 : i + 1
            return !days.indices.contains(earlier) || days[i].prefix(4) != days[earlier].prefix(4)
        }
        guard zip(starts, starts.dropFirst()).contains(where: { ($1 - $0) * 6 < span }) else { return positions }
        if starts.first != 0 { starts.insert(0, at: 0) }
        if starts.last != span { starts.append(span) }
        for (section, (a, b)) in zip(starts, starts.dropFirst()).enumerated() {
            for i in a..<b {
                positions[i] = (Double(section) + Double(i - a) / Double(b - a)) / Double(starts.count - 1)
            }
        }
        return positions
    }

    /// The date index includes diary entries. Stop at the first unloaded day
    /// so the normal anchor request can check it without skipping any photos.
    func yearTarget(from day: String, diaryOnly: (String) -> Bool) -> String {
        guard diaryOnly(day) else { return day }
        let year = day.prefix(4)
        return days.lazy.filter { $0 > day && $0.hasPrefix(year) }.sorted()
            .first { !diaryOnly($0) } ?? day
    }

    func ratio(for day: String) -> Double {
        ratios[day] ?? 0
    }

    func nearest(to ratio: Double) -> String? {
        guard !days.isEmpty else { return nil }
        var lower = 0
        var upper = days.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if positions[middle] < ratio { lower = middle + 1 }
            else { upper = middle }
        }
        if lower > 0 && abs(positions[lower - 1] - ratio) <= abs(positions[lower] - ratio) { lower -= 1 }
        return days[lower]
    }

    func markers(height: Double, spacing: Double = 44) -> [String] {
        let step = max(1, Int(ceil(spacing * Double(max(0, days.count - 1)) / max(1, height))))
        let count = min(days.count, max(2, (days.count - 1) / step + 1))
        guard count > 1 else { return days }
        return (0..<count).map { index in
            days[Int((Double(index) * Double(days.count - 1) / Double(count - 1)).rounded())]
        }
    }

    struct Label: Identifiable {
        let id: String
        let title: String
        let position: Double
        let prefix: String
    }

    /// Empty dates take no space. January 1 is the earliest end of the year's
    /// span, which is the lower end when the album is newest first.
    func labels(height: Double) -> [Label] {
        guard let first = days.first, let last = days.last, height > 0 else { return [] }
        let length = first.prefix(4) != last.prefix(4) ? 4 : first.prefix(7) != last.prefix(7) ? 7 : 10
        var result: [Label] = []
        var start = 0
        for end in 1...days.count {
            let day = days[start]
            let prefix = String(day.prefix(length))
            guard end == days.count || !days[end].hasPrefix(prefix) else { continue }
            let title = length == 4 ? prefix : String(prefix.suffix(2)) + (length == 7 ? "月" : "日")
            let anchor = length == 4 && first > last ? end - 1 : start
            let position = length == 4 ? positions[anchor] : (positions[start] + positions[end - 1]) / 2
            if let previous = result.last, (position - previous.position) * height < 40 {
                if end != days.count || result.count == 1 { start = end; continue }
                result.removeLast()
            }
            result.append(Label(id: days[anchor], title: title, position: position, prefix: prefix))
            start = end
        }
        return result
    }
}

enum NativeMediaRestriction: String, CaseIterable {
    case sharingBlocked = "sharing_blocked"
    case adminOnly = "admin_only"

    var label: String {
        switch self {
        case .sharingBlocked: "禁止外链分享"
        case .adminOnly: "仅管理员可见"
        }
    }

    var symbol: String {
        switch self {
        case .sharingBlocked: "lock"
        case .adminOnly: "eye.slash"
        }
    }
}

struct NativeTimelineShareScope {
    var profiles: Set<Int> = []
    var start: Date?
    var end: Date?
    var omitted: [String] = []

    func selection(from available: [UploadProfile], batch: Bool) -> (ids: Set<Int>, all: Bool, missing: Bool) {
        if !profiles.isEmpty {
            let ids = profiles.intersection(available.map(\.id))
            return (ids, false, ids != profiles)
        }
        let children = batch ? [] : Set(available.filter(\.isChild).map(\.id))
        return (children, children.isEmpty, false)
    }
}

@MainActor final class NativeTimelineStore: ObservableObject {
    private enum Page { case first, older, newer }

    private struct DateWindow {
        let start: Date
        let end: Date

        func intersect(_ other: DateWindow) -> DateWindow {
            let start = max(start, other.start)
            return DateWindow(start: start, end: max(start, min(end, other.end)))
        }
    }

    @Published var items: [NativeTimelineItem] = [] { didSet { groupedCache = nil } }
    @Published var profiles: [UploadProfile] = []
    @Published private(set) var profilesLoading = false
    @Published private(set) var profilesError = ""
    @Published var uploaders: [NativeUploader] = []
    @Published var uploaderID: Int?
    @Published var batchName = ""
    @Published private(set) var uploadersError = ""
    @Published private(set) var uploadersLoading = false
    @Published var selected: Set<Int> = []
    @Published var matchAll = false
    @Published private(set) var familyProfileID: Int?
    @Published var mediaType = ""
    @Published var restriction: NativeMediaRestriction?
    @Published var ascending = false { didSet { railScaleCache = nil } }
    @Published private(set) var byUpload = false {
        didSet {
            groupedCache = nil
            if oldValue != byUpload { availableYears = nil }
        }
    }
    @Published private(set) var year: Int?
    @Published private(set) var availableYears: [Int]?
    @Published var useDateRange = false
    @Published var startDate = Date()
    @Published var endDate = Date()
    @Published private(set) var uploadedMediaIDs: [Int] = [] { didSet { groupedCache = nil } }
    @Published private(set) var anchorMediaID: Int? { didSet { groupedCache = nil } }
    @Published private var dateAnchor: (day: String, filters: String)?
    private var loadedDateAnchor: (day: String, filters: String)?
    @Published private(set) var dates: [String] = [] { didSet { railScaleCache = nil } }
    @Published private(set) var archiveExpanded = false
    @Published private(set) var hasNewer = false
    @Published private(set) var daySharing: [String: Bool] = [:]
    @Published private var recordedMediaVisits: [Int: Int] = [:]
    var showingUploads: Bool { !uploadedMediaIDs.isEmpty }
    var usesUploadOrder: Bool { byUpload && !showingUploads && anchorMediaID == nil }
    var isFocused: Bool { showingUploads || anchorMediaID != nil }
    var anchorDay: String? { dateAnchor?.filters == filterKey ? dateAnchor?.day : nil }
    var displayedAnchorDay: String? { loadedDateAnchor?.filters == filterKey ? loadedDateAnchor?.day : nil }
    var pendingAnchorDay: String? {
        guard !hasLoadedQuery, let anchorDay, loadedQuery == filterKey + "|" + (displayedAnchorDay ?? "") else { return nil }
        return anchorDay
    }
    private var groupedCache: [String: [NativeTimelineItem]]? {
        didSet {
            if groupedCache == nil {
                railScaleCache = nil
                dayAgeCache = [:]
            }
        }
    }
    private var splitDayAges: [String: [NativeDayAge]] = [:]
    private var dayAgeCache: [String: [NativeDayAge]] = [:]
    func dayAges(_ day: String) -> [NativeDayAge] {
        if let ages = splitDayAges[day] ?? dayAgeCache[day] { return ages }
        let ages = NativeDayAge.summarize(groupedItems[day] ?? [])
        dayAgeCache[day] = ages
        return ages
    }
    private var railScaleCache: NativeTimelineScale?
    var groupedItems: [String: [NativeTimelineItem]] {
        if let groupedCache { return groupedCache }
        let dated = favoritesOnly ? items.filter { $0.is_pinned != true } : items
        let groups = Dictionary(grouping: dated, by: groupDay)
        groupedCache = groups
        return groups
    }
    var railDays: [String] { railScale.days }
    var railScale: NativeTimelineScale {
        if let railScaleCache { return railScaleCache }
        let result = NativeTimelineScale(days: orderedDays(Set(dates).union(groupedItems.keys)))
        railScaleCache = result
        return result
    }
    func groupDay(_ item: NativeTimelineItem) -> String {
        guard usesUploadOrder else { return item.day }
        return item.uploadDate.map(NativeDay.string) ?? "日期未知"
    }
    func orderedDays<S: Sequence>(_ days: S) -> [String] where S.Element == String {
        days.sorted { a, b in
            if a == b || a == "日期未知" { return false }
            if b == "日期未知" { return true }
            return ascending ? a < b : a > b
        }
    }
    func mediaPages(_ items: [NativeTimelineItem]) -> [NativeTimelineItem] {
        if favoritesOnly { return items }
        let groups = Dictionary(grouping: items.filter { $0.kind == "media" }, by: groupDay)
        return orderedDays(groups.keys).flatMap { groups[$0] ?? [] }
    }
    var filterKey: String {
        if showingUploads { return "uploads|\(uploadedMediaIDs)" }
        return "\(uploaderID ?? 0)|\(selected.sorted())|\(matchAll)|\(mediaType)|\(restriction?.rawValue ?? "")|\(ascending)|\(byUpload)|\(anchorMediaID ?? 0)|\(year ?? 0)|\(useDateRange)|\(NativeDay.string(startDate))|\(NativeDay.string(endDate))|\(batchName)"
    }
    var queryKey: String { filterKey + "|" + (anchorDay ?? "") }
    var filterCount: Int {
        [year != nil, uploaderID != nil, !batchName.isEmpty, !selected.isEmpty,
         !mediaType.isEmpty, restriction != nil, useDateRange].filter { $0 }.count
    }
    var hasFilters: Bool { filterCount > 0 }
    func resetFilters() {
        uploaderID = nil
        batchName = ""
        selected = []
        matchAll = false
        mediaType = ""
        restriction = nil
        year = nil
        useDateRange = false
    }

    func setYear(_ year: Int?) {
        guard self.year != year else { return }
        self.year = year
        dateAnchor = nil
        resetResults()
        loading = true
    }

    @Published var loading = false
    @Published var error = ""
    @Published var total = 0
    @Published private(set) var cursor: String?
    private var previousCursor: String?
    private var olderPages = 0
    private var newerPages = 0
    private var generation = 0
    private var loadedQuery = ""
    private var loadedCacheRevision = -1
    private var yearIndexRevision = -1
    private var favoriteSubscription: AnyCancellable?
    private var mediaVisitSubscription: AnyCancellable?
    private var accountSubscription: AnyCancellable?
    let session: NativeSession
    let favoritesOnly: Bool
    init(session: NativeSession, favoritesOnly: Bool = false) {
        self.session = session
        self.favoritesOnly = favoritesOnly
        favoriteSubscription = session.favoriteChanged.sink { [weak self] change in
            guard let self, let index = items.firstIndex(where: { $0.kind == "media" && $0.id == change.id }) else { return }
            items[index].is_favorite = change.value
        }
        accountSubscription = session.$account.map { $0?.family_profile_id }.removeDuplicates().sink { [weak self] id in
            self?.familyProfileID = id
        }
        mediaVisitSubscription = session.mediaVisited.sink { [weak self] visit in
            guard let self, visit.count > (recordedMediaVisits[visit.id] ?? 0) else { return }
            recordedMediaVisits[visit.id] = visit.count
        }
    }
    func visitCount(for item: NativeTimelineItem) -> Int? {
        guard item.kind == "media" else { return nil }
        return recordedMediaVisits[item.id].map { max($0, item.visit_count ?? 0) } ?? item.visit_count
    }
    func focusOnUploads(_ ids: [Int]) {
        var seen = Set<Int>()
        let ids = ids.filter { $0 > 0 && seen.insert($0).inserted }
        guard uploadedMediaIDs != ids || anchorMediaID != nil || anchorDay != nil else { return }
        anchorMediaID = nil
        dateAnchor = nil
        resetResults()
        loading = !ids.isEmpty
        uploadedMediaIDs = ids
    }
    private func resetResults() {
        generation += 1
        items = []; total = 0; cursor = nil; loadedQuery = ""; loading = false; error = ""
        loadedDateAnchor = nil
        archiveExpanded = false; hasNewer = false; previousCursor = nil
        daySharing = [:]
        splitDayAges = [:]
        dates = []
    }
    func locate(_ item: NativeTimelineItem, expandingArchive: Bool = false) {
        resetFilters()
        byUpload = false
        ascending = false
        uploadedMediaIDs = []
        anchorMediaID = item.id
        dateAnchor = nil
        resetResults()
        archiveExpanded = expandingArchive
        loading = true
    }
    func showRecentUploads() {
        focusOnUploads([])
        resetFilters()
        byUpload = true
        ascending = false
        resetResults()
    }
    func setUploadOrder(_ enabled: Bool) {
        guard byUpload != enabled else { return }
        byUpload = enabled
        dateAnchor = nil
        resetResults()
        loading = true
    }
    func showDay(_ day: String) {
        guard let date = NativeDay.date(day) else { return }
        resetFilters()
        byUpload = false
        startDate = date; endDate = date; useDateRange = true
        focusOnUploads([])
    }
    func resetForAccountChange() {
        resetResults()
        recordedMediaVisits = [:]
        profiles = []
        uploaders = []
        uploadersError = ""
        profilesError = ""
        availableYears = nil
        uploadedMediaIDs = []
        anchorMediaID = nil
        dateAnchor = nil
        byUpload = false
        resetFilters()
    }

    func loadAvailableYears(refresh: Bool = false) async {
        let revision = session.cacheRevision
        guard !isFocused, let scope = session.cacheScope,
              refresh || availableYears == nil || yearIndexRevision != revision else { return }
        let uploadOrder = usesUploadOrder
        struct YearIndex: Decodable { var years: [Int] }
        let params = dateBasisFilters + [URLQueryItem(name: "years_only", value: "true")]
        guard let index: YearIndex = try? await session.get(nativeQueryPath("/timeline", params), refresh: refresh),
              !Task.isCancelled, scope == session.cacheScope, revision == session.cacheRevision,
              uploadOrder == usesUploadOrder, !isFocused else { return }
        availableYears = index.years
        yearIndexRevision = revision
    }

    private func updateYearIndex(_ dates: [String], revision: Int) {
        availableYears = Set(dates.compactMap { Int($0.prefix(4)) }).sorted(by: >)
        yearIndexRevision = revision
    }
    var hasLoadedQuery: Bool { loadedQuery == queryKey }
    var needsLoad: Bool { !hasLoadedQuery || loadedCacheRevision != session.cacheRevision }
    func loadIfNeeded() async {
        guard needsLoad else { return }
        if hasLoadedQuery { await reloadLoadedPages() }
        else { await load() }
    }
    func load(more: Bool = false, refresh: Bool = false) async {
        if !more, let dateAnchor, dateAnchor.filters != filterKey { self.dateAnchor = nil }
        await loadPage(more ? .older : .first, refresh: refresh)
        if !more && archiveExpanded && anchorDay == nil && error.isEmpty { await loadNewer() }
    }
    func reloadLoadedPages() async {
        guard hasLoadedQuery else { return }
        await loadPage(.first, refresh: true, preservingWindow: true)
    }
    func expandArchive(onPrepend: (([NativeTimelineItem]) -> Void)? = nil) async {
        guard anchorMediaID != nil, !archiveExpanded, !loading, loadedQuery == queryKey else { return }
        archiveExpanded = true
        hasNewer = true
        await loadNewer(onPrepend: onPrepend)
    }
    func jump(to day: String) {
        guard railDays.contains(day) else { return }
        // Keep filters and the date index; only replace the loaded cursor window.
        dateAnchor = (day, filterKey)
    }
    func cancelDateJump() {
        guard pendingAnchorDay != nil else { return }
        generation += 1
        dateAnchor = loadedDateAnchor
        loading = false
        error = ""
    }
    func loadNewer(onPrepend: (([NativeTimelineItem]) -> Void)? = nil) async {
        guard archiveExpanded, hasNewer else { return }
        await loadPage(.newer, onPrepend: onPrepend)
    }

    private var dateBasisFilters: [URLQueryItem] {
        guard usesUploadOrder else { return [] }
        return [
            URLQueryItem(name: "date_basis", value: "upload"),
            URLQueryItem(name: "timezone_offset_minutes", value: String(TimeZone.current.secondsFromGMT() / 60)),
        ]
    }

    private var timelineFilters: [URLQueryItem] {
        var params = dateBasisFilters + [URLQueryItem(name: "group_folders", value: "false"),
                                         URLQueryItem(name: "order", value: ascending ? "asc" : "desc")]
        if favoritesOnly { params.append(URLQueryItem(name: "favorites_only", value: "true")) }
        if let anchorMediaID { params.append(URLQueryItem(name: "anchor_media_id", value: String(anchorMediaID))) }
        if let anchorDay { params.append(URLQueryItem(name: "anchor_day", value: anchorDay)) }
        if ["photo", "video", "live_photo"].contains(mediaType) { params.append(URLQueryItem(name: "media_type", value: mediaType)) }
        if let uploaderID { params.append(URLQueryItem(name: "owner_id", value: String(uploaderID))) }
        if !batchName.isEmpty { params.append(URLQueryItem(name: "batch_name", value: batchName)) }
        if let restriction { params.append(URLQueryItem(name: "restriction", value: restriction.rawValue)) }
        if selected.count > 1 && matchAll { params.append(URLQueryItem(name: "match", value: "all")) }
        if let me = familyProfileID, selected.contains(me), selected.count == 1 || matchAll {
            params.append(URLQueryItem(name: "contains_me", value: "true"))
            params.append(URLQueryItem(name: "expected_family_profile_id", value: String(me)))
        }
        params += selected.sorted().map { URLQueryItem(name: "child_id", value: String($0)) }
        return params
    }

    private func dayWindow(from start: Date, through end: Date) -> DateWindow {
        let calendar = Calendar(identifier: .gregorian)
        return DateWindow(start: calendar.startOfDay(for: start),
                          end: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))!)
    }

    private var dateWindow: DateWindow? {
        let days = useDateRange ? dayWindow(from: startDate, through: endDate) : nil
        let calendar = Calendar(identifier: .gregorian)
        guard let year, let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(byAdding: .year, value: 1, to: start) else { return days }
        let annual = DateWindow(start: start, end: end)
        return days?.intersect(annual) ?? annual
    }

    func shareScope(hasSelection: Bool = false) -> NativeTimelineShareScope {
        var input = NativeTimelineShareScope(profiles: selected)
        if matchAll && selected.count > 1 { input.omitted.append("人物需同时出现") }
        if !mediaType.isEmpty { input.omitted.append("媒体类型") }
        if restriction != nil { input.omitted.append("权限范围") }
        if uploaderID != nil { input.omitted.append("上传人") }
        if !batchName.isEmpty { input.omitted.append("上传批次") }
        if favoritesOnly { input.omitted.append("仅收藏") }
        if showingUploads || hasSelection { input.omitted.append("仅限已勾选的影像") }
        if usesUploadOrder {
            input.omitted.append("上传日期")
        } else if let window = dateWindow {
            input.start = window.start
            input.end = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: window.end)
        }
        return input
    }

    private func dateParameters(_ window: DateWindow) -> [URLQueryItem] {
        func format(_ date: Date) -> String {
            usesUploadOrder ? String(date.ISO8601Format().dropLast()) : NativeDay.string(date) + "T00:00:00"
        }
        return [
            URLQueryItem(name: "start", value: format(window.start)),
            URLQueryItem(name: "end", value: format(window.end)),
        ]
    }

    func uploadDayTotal(_ day: String) async throws -> Int? {
        guard usesUploadOrder, let date = NativeDay.date(day) else { return nil }
        let request = queryKey
        let day = dayWindow(from: date, through: date)
        let window = dateWindow?.intersect(day) ?? day
        let params = timelineFilters + dateParameters(window) + [URLQueryItem(name: "page_size", value: "1")]
        let result: NativeTimelinePage = try await session.get(nativeQueryPath("/timeline", params))
        return request == queryKey ? result.total : nil
    }

    private func loadPage(_ direction: Page, refresh: Bool = false, preservingWindow: Bool = false,
                          onPrepend: (([NativeTimelineItem]) -> Void)? = nil) async {
        if direction != .first && (loading || loadedQuery != queryKey) { return }
        if direction == .older && cursor == nil { return }
        if !showingUploads && useDateRange && NativeDay.string(startDate) > NativeDay.string(endDate) {
            error = "结束日期不能早于开始日期。"; return
        }
        generation += 1
        let ticket = generation
        let requestedQuery = queryKey
        let requestedRevision = session.cacheRevision
        defer { if ticket == generation { loading = false } }
        loading = true; error = ""
        if showingUploads {
            do {
                var uploads: [NativeTimelineItem] = []
                let ids = uploadedMediaIDs
                for start in stride(from: 0, to: ids.count, by: 100) {
                    try Task.checkCancellation()
                    guard ticket == generation else { return }
                    let chunk = Array(ids[start..<min(start + 100, ids.count)])
                    let response: NativeSelectedMedia = try await session.personal("/family/selection", json: ["ids": chunk])
                    uploads += response.items
                }
                guard ticket == generation, requestedQuery == queryKey, !Task.isCancelled else { return }
                items = uploads; total = uploads.count; loadedQuery = requestedQuery
                loadedCacheRevision = requestedRevision
            } catch { if ticket == generation && !Task.isCancelled { self.error = friendly(error) } }
            return
        }
        var params = timelineFilters + [
            URLQueryItem(name: "page_size", value: "40"),
            URLQueryItem(name: "include_media_visits", value: "true"),
            URLQueryItem(name: "include_day_ages", value: "true"),
        ]
        if !usesUploadOrder { params.append(URLQueryItem(name: "media_positions", value: "true")) }
        if let dateWindow { params += dateParameters(dateWindow) }
        do {
            if direction == .first {
                // Replace the window only after every requested page has arrived, so the
                // scroll view never briefly shrinks to the first page after an edit.
                let followingCount = preservingWindow ? max(1, olderPages) : 1
                let precedingCount = preservingWindow ? max(archiveExpanded ? 1 : 0, newerPages) : (anchorDay == nil ? 0 : 1)
                let requestParams = params
                let includeDates = !isFocused && !favoritesOnly
                async let following = fetchPages(requestParams, count: followingCount, refresh: refresh, includeDates: includeDates)
                async let preceding = fetchPages(requestParams, count: precedingCount, refresh: refresh, before: true)
                let (after, before) = try await (following, preceding)
                guard ticket == generation, requestedQuery == queryKey, !Task.isCancelled, let first = after.first else { return }
                let pages = Array(before.reversed()) + after
                var seen = Set<String>()
                splitDayAges = pages.reduce(into: [:]) { result, page in
                    result.merge(page.split_day_ages ?? [:]) { _, current in current }
                }
                daySharing = pages.reduce(into: [:]) { result, page in
                    result.merge(page.day_sharing ?? [:]) { _, current in current }
                }
                items = pages.flatMap(\.items).filter { seen.insert($0.stableID).inserted }
                total = first.total
                dates = first.dates ?? []
                if !isFocused, !hasFilters, let dates = first.dates { updateYearIndex(dates, revision: requestedRevision) }
                cursor = after.last?.next_cursor
                previousCursor = before.last?.previous_cursor
                olderPages = after.count
                newerPages = before.count
                if anchorMediaID == nil { archiveExpanded = anchorDay != nil }
                hasNewer = before.isEmpty ? archiveExpanded && anchorDay == nil : previousCursor != nil
                loadedDateAnchor = dateAnchor
                loadedQuery = requestedQuery
                loadedCacheRevision = requestedRevision
            } else {
                let before = direction == .newer
                let pages = try await fetchPages(params, count: 1, refresh: refresh, before: before,
                                                 cursor: before ? previousCursor : cursor)
                guard ticket == generation, requestedQuery == queryKey, !Task.isCancelled, let page = pages.first else { return }
                let existing = Set(items.map(\.stableID))
                let added = page.items.filter { !existing.contains($0.stableID) }
                splitDayAges.merge(page.split_day_ages ?? [:]) { _, current in current }
                daySharing.merge(page.day_sharing ?? [:]) { _, current in current }
                if before {
                    if !added.isEmpty {
                        onPrepend?(added)
                        items.insert(contentsOf: added, at: 0)
                    }
                    previousCursor = page.previous_cursor
                    hasNewer = previousCursor != nil
                    newerPages += 1
                } else {
                    items += added
                    cursor = page.next_cursor
                    olderPages += 1
                }
                total = page.total
            }
        } catch {
            guard ticket == generation, !Task.isCancelled else { return }
            self.error = friendly(error)
        }
    }

    private func fetchPages(_ params: [URLQueryItem], count: Int, refresh: Bool, includeDates: Bool = false,
                            before: Bool = false, cursor: String? = nil) async throws -> [NativeTimelinePage] {
        var pages: [NativeTimelinePage] = []
        var next = cursor
        for index in 0..<count {
            try Task.checkCancellation()
            var pageParams = params
            if before { pageParams.append(URLQueryItem(name: "before", value: "true")) }
            if let next { pageParams.append(URLQueryItem(name: "cursor", value: next)) }
            if index == 0 && includeDates { pageParams.append(URLQueryItem(name: "include_dates", value: "true")) }
            let page: NativeTimelinePage = try await session.get(nativeQueryPath("/timeline", pageParams), refresh: refresh || favoritesOnly)
            pages.append(page)
            next = before ? page.previous_cursor : page.next_cursor
            if next == nil { break }
        }
        return pages
    }

    func setDaySharing(_ day: String, allowed: Bool) async throws {
        guard session.isAdmin else { throw NativeAPIError(status: 403, message: "只有管理员可以修改当天分享设置。") }
        try await session.write("/timeline/days/\(day)/sharing", json: ["share_allowed": allowed])
        daySharing[day] = allowed
    }
    func loadProfiles(refresh: Bool = false) async {
        guard !profilesLoading, let owner = session.account?.id else { return }
        profilesLoading = true
        profilesError = ""
        defer { profilesLoading = false }
        do {
            let current: [UploadProfile] = try await session.get("/children", refresh: refresh)
            guard !Task.isCancelled, session.account?.id == owner else { return }
            profiles = current
        } catch {
            if !Task.isCancelled && session.account?.id == owner { profilesError = friendly(error) }
        }
    }

    func loadUploaders(refresh: Bool = false) async {
        guard !uploadersLoading, let owner = session.account?.id else { return }
        uploadersLoading = true
        uploadersError = ""
        defer { uploadersLoading = false }
        do {
            let current: [NativeUploader] = try await session.get("/uploaders", refresh: refresh)
            guard !Task.isCancelled, session.account?.id == owner else { return }
            uploaders = current
        } catch {
            if !Task.isCancelled && session.account?.id == owner { uploadersError = friendly(error) }
        }
    }

    func reorder(_ source: NativeTimelineItem, relativeTo target: NativeTimelineItem) async {
        guard !usesUploadOrder, !isFocused, source.kind == "media", target.kind == "media", source.day == target.day,
              source.folder_id == target.folder_id, !loading, source.editable(by: session.account), target.editable(by: session.account),
              let from = items.firstIndex(where: { $0.stableID == source.stableID }),
              let to = items.firstIndex(where: { $0.stableID == target.stableID }), from != to else { return }
        loading = true
        defer { loading = false }
        do {
            try await session.write("/media/reorder", method: "POST", json: [
                "media_ids": [source.id], "target_id": target.id, "placement": from < to ? "after" : "before",
            ])
            await load()
        } catch { self.error = friendly(error) }
    }
}


struct NativeSearchStatus: Decodable {
    let enabled: Bool
    let total: Int
    let indexed: Int
    let failed: Int
}
struct NativeSearchPage: Decodable {
    typealias Filters = NativeSearchCompletion.Filters

    let items: [NativeTimelineItem]
    let search_id: String
    let page: Int
    let total: Int
    let page_size: Int
    let indexed: Int?
    let filters: Filters?
}

extension NativeSearchPage {
    init(_ completion: NativeSearchCompletion, items: [NativeTimelineItem]) {
        self.init(items: items, search_id: completion.search_id, page: completion.page, total: completion.total,
                  page_size: completion.page_size,
                  indexed: completion.indexed, filters: completion.filters)
    }
}

/// Keep the first visible slot for an item even when another search source finishes later.
/// A diary can have the same numeric id as a photo.
struct NativeSearchFeed {
    private(set) var items: [NativeTimelineItem] = []
    private var index: [String: Int] = [:]
    private var scenes: Set<String> = []
    private var withdrawn: Set<String> = []

    mutating func insert(_ incoming: [NativeTimelineItem], scene: Bool) {
        for item in incoming {
            let key = item.stableID
            if scene {
                scenes.insert(key)
                withdrawn.remove(key)
            } else if withdrawn.contains(key) {
                continue
            }
            if let slot = index[key] {
                if scene || !scenes.contains(key) { items[slot] = item }
            } else {
                index[key] = items.count
                items.append(item)
            }
        }
    }

    mutating func finishScenes(_ confirmed: [NativeTimelineItem]) {
        // The final server page is authoritative if visibility changed mid-stream.
        let keep = Set(confirmed.map(\.stableID))
        if !scenes.isSubset(of: keep) {
            // A slower text response must not restore an invalidated stream hit.
            withdrawn.formUnion(scenes.subtracting(keep))
            items.removeAll { withdrawn.contains($0.stableID) }
            index = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.stableID, $0) })
            scenes = keep
        }
        insert(confirmed, scene: true)
    }

    mutating func remove(_ item: NativeTimelineItem) {
        let key = item.stableID
        guard let slot = index.removeValue(forKey: key) else { return }
        scenes.remove(key)
        withdrawn.insert(key)
        items.remove(at: slot)
        for i in slot..<items.endIndex { index[items[i].stableID] = i }
    }
}

struct NativeSearchResults {
    let query: String
    let searchID: String
    let indexed: Int?
    let filters: NativeSearchPage.Filters?
    private(set) var items: [NativeTimelineItem] = []
    private(set) var total = 0
    private(set) var page = 0
    private var pageSize = 1

    var nextPage: Int? { page * pageSize < total ? page + 1 : nil }

    init(query: String, firstPage: NativeSearchPage) {
        self.query = query
        searchID = firstPage.search_id
        indexed = firstPage.indexed
        filters = firstPage.filters
        append(firstPage)
    }

    mutating func append(_ result: NativeSearchPage) {
        page = result.page
        pageSize = result.page_size
        total = result.total
        guard total > 0 else {
            items.removeAll()
            return
        }
        var seen = Set(items.map(\.id))
        items.append(contentsOf: result.items.filter { seen.insert($0.id).inserted })
    }

    mutating func remove(_ id: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        total = max(0, total - 1)
    }
}

/// A ten-second shooting window is only a display hint. The collection and selection always retain all originals.
struct NativeCaptureStacks {
    let groups: [String: [NativeTimelineItem]]
    let visible: [NativeTimelineItem]

    init(_ items: [NativeTimelineItem], enabled: Bool, expanded: Set<String>, covers: [String: Int]) {
        guard enabled && items.count > 8 else { groups = [:]; visible = items; return }
        let mapped = Dictionary(grouping: items.filter { $0.capture_stack != nil }, by: { $0.capture_stack! })
            .filter { $0.value.count >= 3 }
        groups = mapped
        var seen = Set<String>()
        visible = items.compactMap { row in
            guard let key = row.capture_stack, let members = mapped[key], !expanded.contains(key) else { return row }
            guard seen.insert(key).inserted else { return nil }
            return members.first { $0.id == covers[key] } ?? row
        }
    }
}

/// A drill-down always owns its query. Popping it restores the source's exact viewport and filters.
enum NativeAlbumRoute {
    case recent
    case favorites
    case profile(Int, String)
    case uploaded([Int])
    case archive(NativeTimelineItem)
    case day(String)

    var title: String {
        switch self {
        case .recent: "最近加入"
        case .favorites: "我的收藏"
        case .profile(_, let name): name + "的相册"
        case .uploaded: "本次上传"
        case .archive: "归档位置"
        case .day(let day): day
        }
    }

    @MainActor func makeStore(session: NativeSession) -> NativeTimelineStore {
        if case .favorites = self { return NativeTimelineStore(session: session, favoritesOnly: true) }
        let result = NativeTimelineStore(session: session)
        switch self {
        case .recent: result.showRecentUploads()
        case .profile(let id, _): result.selected = [id]
        case .uploaded(let ids): result.focusOnUploads(ids)
        case .archive(let item): result.locate(item)
        case .day(let day): result.showDay(day)
        case .favorites: break
        }
        return result
    }
}

/// Consecutive notifications from a single uploader, preserving server order across pages.
struct NativeUploadAlert: Decodable {
    let batch_id: UUID
    let last_id: Int
    let uploader: String
    let photos: Int
    let videos: Int

    var caption: String {
        var counts = [String]()
        if photos > 0 { counts.append("\(photos) 张照片") }
        if videos > 0 { counts.append("\(videos) 个视频") }
        return uploader + "上传了 " + counts.joined(separator: "和 ")
    }
}

struct NativeUploadGroup: Identifiable {
    let id: Int
    var items: [NativeTimelineItem]
    var total: Int { items.last?.upload_batch_total ?? items.count }
    var unread: Int { items.lazy.filter { $0.unread == true }.count }

    static func grouped(_ rows: [NativeTimelineItem], calendar: Calendar = .current) -> [Self] {
        var groups: [Self] = []
        var firstDate: Date?
        for row in rows {
            let date = row.uploadDate
            if let batch = row.upload_batch_id, groups.last?.items.first?.upload_batch_id == batch {
                groups[groups.count - 1].items.append(row)
            } else if row.upload_batch_id == nil, let first = groups.last?.items.first,
               first.upload_batch_id == nil, let firstDate, let date,
               let owner = first.owner_id, owner == row.owner_id,
               first.batch_name == row.batch_name,
               calendar.isDate(firstDate, inSameDayAs: date),
               abs(firstDate.timeIntervalSince(date)) <= 10 * 60 {
                groups[groups.count - 1].items.append(row)
            } else {
                firstDate = date
                groups.append(.init(id: row.notice_id ?? row.id, items: [row]))
            }
        }
        return groups
    }
}
