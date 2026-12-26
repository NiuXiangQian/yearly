import Foundation
import Combine

extension MemoryReviewSubject {
    var media: NativeTimelineItem {
        switch self { case .face(_, let item), .pet(_, let item): return item }
    }
    var candidates: [MemoryMatchCandidate] {
        switch self { case .face(let f, _): return f.candidates; case .pet(let p, _): return p.candidates }
    }
    var thumbnail: String {
        switch self { case .face(let f, _): return f.thumbnail; case .pet(let p, _): return p.thumbnail }
    }
    var seconds: Double? {
        switch self { case .face(let f, _): return f.frame_seconds; case .pet(let p, _): return p.frame_seconds }
    }
    var box: [Double]? {
        if case .face(let face, _) = self { return face.box }
        return nil
    }
}

/// Suggestions are disposable. Only an explicit confirmation changes a reference or an album.
struct SmartReviewGroup: Identifiable {
    let members: [MemoryReviewSubject]
    var id: String { members.map(\.id).joined(separator: "|") }
    var suggestion: MemoryMatchCandidate? { members.first?.candidates.first }

    static func organize(_ subjects: [MemoryReviewSubject]) -> (groups: [Self], singles: [MemoryReviewSubject]) {
        var buckets: [String: [MemoryReviewSubject]] = [:]
        var keys: [String] = []
        for subject in subjects where subject.canConfirmInBatch {
            let first = subject.candidates.first
            if let first {
                guard first.similarity >= (subject.kind == .face ? 0.65 : 0.84),
                      first.similarity - (subject.candidates.dropFirst().first?.similarity ?? 0) >= 0.08 else { continue }
            }
            let key: String
            switch subject {
            case .face(let face, _):
                guard let anchor = face.review_group_id else { continue }
                key = "face-\(anchor)-\(first?.child_id ?? 0)"
            case .pet:
                guard let first, subject.media.day != "日期未知" else { continue }
                key = "dog-\(subject.media.day)-\(first.child_id)"
            }
            if buckets[key] == nil { keys.append(key) }
            let current = buckets[key, default: []]
            guard current.count < 24, !current.contains(where: { $0.mediaID == subject.mediaID }) else { continue }
            buckets[key, default: []].append(subject)
        }
        let groups = keys.compactMap { key -> Self? in
            guard let members = buckets[key], members.count > 1 else { return nil }
            return Self(members: members)
        }
        let grouped = Set(groups.flatMap { $0.members.map(\.id) })
        return (groups, subjects.filter { $0.canConfirmInBatch && !grouped.contains($0.id) })
    }
}

extension NativeMemoryReviewStore {
    /// Do not apply a stale crop by its position after a review or a re-index.
    func confirmPending(_ chosen: [MemoryReviewSubject], as profileID: Int) async -> Bool {
        guard !busy, !chosen.isEmpty else { return false }
        clearBatchSelection()
        defer { clearBatchSelection() }
        for subject in chosen {
            guard let current = subjects.first(where: { $0.id == subject.id }),
                  current.canConfirmInBatch, canToggleBatchSelection(subject) else { return false }
            if case .pet(let old, _) = subject, case .pet(let latest, _) = current,
               old.selection_key != latest.selection_key { return false }
            toggleBatchSelection(subject)
        }
        guard batchSelection.count == chosen.count else { return false }
        return await confirmSelected(childID: profileID)
    }
}

struct NativeHighlight: Identifiable {
    struct Shot: Identifiable {
        let media: NativeTimelineItem
        var id: Int { media.id }
        let score: Int
        let reason: String
        let scene: String?
        let composition: String?
        let group: Int
    }
    let day: String
    let title: String
    let shots: [Shot]
    let recommended: Set<Int>
    var id: Int { shots[0].id }
    var suggested: [Shot] { shots.filter { recommended.contains($0.id) } }

    func siblings(of shot: Shot) -> [Shot] { shots.filter { $0.group == shot.group } }

    func replacing(_ shot: Shot, with chosen: Shot, in selected: Set<Int>) -> Set<Int> {
        guard shot.group == chosen.group else { return selected }
        let sameSeries = siblings(of: shot).filter { selected.contains($0.id) }
        let previous = !selected.contains(shot.id) && sameSeries.count == 1 ? sameSeries[0].id : shot.id
        return selected.subtracting([previous]).union([chosen.id])
    }

    static let prefix = "精选 · "
    static func label(_ item: NativeTimelineItem) -> String? {
        let values = (item.tags ?? []) + [item.title, item.batch_name, item.location_name, item.remark].compactMap { $0 }
        let text = values.joined(separator: " ")
        let scenes: [(String, [String])] = [
            ("海边", ["海滩","沙滩","海边","大海","海岸","海水"]),
            ("生日", ["生日","吹蜡烛"]), ("春节", ["春节","过年","除夕"]),
            ("动物园", ["动物园"]), ("公园", ["公园","草坪","草地"]),
            ("游乐园", ["游乐场","游乐园","乐园"]), ("露营", ["露营","帐篷"]),
            ("雪地", ["下雪","雪地","雪人"]), ("餐桌", ["美食","聚餐","餐厅","晚餐"]),
            ("家里", ["客厅","卧室","家中","家里"])
        ]
        return scenes.first { $0.1.contains(where: text.contains) }?.0
    }

    private static func separates(_ a: NativeTimelineItem, _ b: NativeTimelineItem) -> Bool {
        guard let x = seconds(a), let y = seconds(b) else { return false }
        if a.taken_at_local?.prefix(10) != b.taken_at_local?.prefix(10) { return true }
        let delta = y - x
        if delta >= 4 * 3600 { return true }
        guard delta >= 1200 else { return false }
        if let lat1 = a.latitude, let lat2 = b.latitude, let lon1 = a.longitude, let lon2 = b.longitude {
            let dx = (lon2 - lon1) * cos((lat1 + lat2) * .pi / 360)
            if hypot(lat2 - lat1, dx) * 111 > 22 { return true }
        }
        return delta >= 5400 && label(a) != nil && label(b) != nil && label(a) != label(b)
    }

    private static func seconds(_ item: NativeTimelineItem) -> Int? {
        guard item.time_unknown != true, let value = item.taken_at_local, value.count >= 19 else { return nil }
        let hms = value.dropFirst(11).prefix(8).split(separator: ":").compactMap { Int($0) }
        return hms.count == 3 ? hms[0] * 3600 + hms[1] * 60 + hms[2] : nil
    }

    private static func isRun(_ a: NativeTimelineItem, _ b: NativeTimelineItem) -> Bool {
        guard a.media_type == "photo", b.media_type == "photo",
              let stack = a.capture_stack, !stack.isEmpty else { return false }
        return stack == b.capture_stack
    }

    static func stories(_ items: [NativeTimelineItem], clarity: [Int: Int]) -> [Self] {
        let days = Dictionary(grouping: items.filter {
            $0.kind == "media" && $0.primary != nil && $0.day != "日期未知"
        }, by: \.day)
        var stories: [Self] = []
        for day in days.keys.sorted(by: >) {
            let sorted = days[day, default: []].sorted {
                ($0.taken_at_local ?? "", $0.id) < ($1.taken_at_local ?? "", $1.id)
            }
            var parts: [[NativeTimelineItem]] = []
            for item in sorted {
                if let prior = parts.last?.last, !separates(prior, item) {
                    parts[parts.count - 1].append(item)
                } else { parts.append([item]) }
            }
            for part in parts.reversed() where part.count >= 3 {
                stories.append(build(day: day, items: part, clarity: clarity))
            }
        }
        return stories
    }

    private static func build(day: String, items: [NativeTimelineItem], clarity: [Int: Int]) -> Self {
        var digests = [String: Int]()
        var shots = [Shot]()
        var scenes = [String: Int]()
        var places = [String: Int]()
        for item in items {
            var group = item.id
            if let previous = shots.last, isRun(previous.media, item) { group = previous.group }
            if let hash = item.primary?.sha256, !hash.isEmpty, item.media_type != "live_photo" || item.motion?.sha256?.isEmpty == false {
                let key = hash + ":" + (item.motion?.sha256 ?? "")
                group = digests[key] ?? group
                digests[key] = group
            }
            let scene = label(item)
            if let scene { scenes[scene, default: 0] += 1 }
            if let place = item.location_name?.trimmingCharacters(in: .whitespacesAndNewlines),
               !place.isEmpty, place.count <= 16 { places[place, default: 0] += 1 }
            let favorite = item.is_favorite == true
            let people = item.child_ids?.count ?? item.children?.count ?? 0
            let tags = (item.tags ?? []).joined(separator: " ")
            let composition: String?
            if people > 1 || tags.contains("合照") || tags.contains("全家福") { composition = "合照" }
            else if item.children?.contains(where: \.isChild) == true || tags.contains("宝宝") {
                composition = tags.contains("特写") ? "宝宝特写" : "孩子"
            } else if item.children?.contains(where: { $0.profile_type == "pet" }) == true { composition = "宠物" }
            else if ["风景", "全景", "日落", "晚霞", "远景"].contains(where: tags.contains) { composition = "风景" }
            else if tags.contains("特写") { composition = "特写" }
            else { composition = nil }
            let clear = clarity[item.id]
            let smile = (item.tags ?? []).contains { $0.contains("微笑") || $0.contains("大笑") || $0.contains("笑容") }
            let score = (clear ?? 3) * 10 + (favorite ? 32 : 0) + min(people, 3) * 3 + (smile ? 6 : 0)
                + (min(item.width ?? 0, item.height ?? 0) >= 1080 ? 2 : 0)
            let reason: String
            if favorite { reason = "你收藏过这张" }
            else if (clear ?? 0) >= 4 { reason = smile ? "有笑容，画面清晰" : "画面清晰" }
            else if smile { reason = "记录了笑容" }
            else if people > 1 { reason = "关联了多位家人或宠物" }
            else if let composition { reason = "保留这组里的" + composition }
            else if people == 1 { reason = "已关联家人或宠物" }
            else { reason = "保留这一段的画面" }
            shots.append(Shot(media: item, score: score, reason: reason, scene: scene, composition: composition, group: group))
        }
        func most(_ counts: [String: Int]) -> String? {
            counts.keys.sorted { (-(counts[$0] ?? 0), $0) < (-(counts[$1] ?? 0), $1) }.first
        }
        let scene = most(scenes)
        let title: String
        if scene == "生日" { title = "生日快乐" }
        else if let theme = most(places) ?? scene { title = theme + "的一天" }
        else { title = "一起的时光" }

        // Keep a single representative of each burst. Spread the picks over the outing,
        // with a bonus for scenes and people not yet represented in the current collection.
        let best = Dictionary(grouping: shots, by: \.group).values.compactMap { series in
            series.max { ($0.score, -$0.id) < ($1.score, -$1.id) }
        }
        let count = min(best.count, min(12, max(3, Int(ceil(Double(shots.count) / 6)))))
        let order = Dictionary(uniqueKeysWithValues: shots.enumerated().map { ($0.element.id, $0.offset) })
        var chosen = Set<Int>(), represented = Set<Int>(), visited = Set<String>(), positions = [Int]()
        var compositions = Set<String>()
        for _ in 0..<count {
            func rank(_ shot: Shot) -> (Int, Int) {
                let i = order[shot.id] ?? 0
                let gap = positions.map { abs($0 - i) }.min() ?? 0
                let distance = min(24, gap * count * 2 / shots.count)
                let variety = Set(shot.media.child_ids ?? []).subtracting(represented).isEmpty ? 0 : 10
                let sceneBonus = shot.scene.map { visited.contains($0) ? 0 : 8 } ?? 0
                let subjectBonus = shot.composition.map { compositions.contains($0) ? 0 : 16 } ?? 0
                return (shot.score + distance + variety + sceneBonus + subjectBonus, -i)
            }
            guard let pick = best.filter({ !chosen.contains($0.id) }).max(by: { rank($0) < rank($1) }) else { break }
            chosen.insert(pick.id)
            represented.formUnion(pick.media.child_ids ?? [])
            if let scene = pick.scene { visited.insert(scene) }
            if let composition = pick.composition { compositions.insert(composition) }
            positions.append(order[pick.id] ?? 0)
        }
        return Self(day: day, title: title, shots: shots, recommended: chosen)
    }
}

@MainActor final class NativeHighlightStore: ObservableObject {
    let session: NativeSession
    @Published private(set) var plans: [NativeHighlight] = []
    @Published private(set) var saved: [NativeTimelineItem] = []
    @Published private(set) var next: String?
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var error = ""
    @Published private(set) var historyError = ""
    @Published private(set) var loadingHistory = false
    @Published private(set) var nextHistoryPage: Int?
    private var archive: [NativeTimelineItem] = []
    private var clarity: [Int: Int] = [:]
    private var archivedSelections: Set<Int> = []
    private var draftPlans: [NativeHighlight] = []
    private var justSaved: NativeTimelineItem?

    init(session: NativeSession) { self.session = session }

    private func updatePlans() {
        let used = archivedSelections.union(saved.flatMap { $0.media_ids ?? [] })
        plans = draftPlans.filter { story in !story.shots.contains { used.contains($0.id) } }
    }

    // A cursor can cut through a burst. Wait for the day boundary before suggesting a cover.
    func load(more: Bool = false) async {
        guard !loading, session.isAdmin, !more || next != nil else { return }
        loading = true
        defer { loading = false }
        let scope = session.cacheScope
        do {
            var loaded = more ? archive : []
            var seen = Set(loaded.map(\.stableID))
            var cursor = more ? next : nil
            let startDay = loaded.last?.day
            var inspected = 0
            repeat {
                var args = [URLQueryItem(name: "group_folders", value: "false"), URLQueryItem(name: "page_size", value: "100")]
                if let cursor { args.append(URLQueryItem(name: "cursor", value: cursor)) }
                let page: NativeTimelinePage = try await session.get(nativeQueryPath("/timeline", args), refresh: true)
                try Task.checkCancellation()
                guard scope == session.cacheScope else { return }
                loaded += page.items.filter { seen.insert($0.stableID).inserted }
                inspected += 1
                cursor = page.next_cursor
            } while cursor != nil && inspected < 3 && loaded.last?.day == (startDay ?? loaded.first?.day)

            if !more {
                // This endpoint reads already-computed scores. Never start a paid quality scan here.
                let scores: NativeCurationQueue? = try? await session.get("/curation/groups?scope=all&limit=24")
                try Task.checkCancellation()
                guard scope == session.cacheScope else { return }
                clarity = [:]
                for item in scores?.items.flatMap(\.items) ?? [] {
                    if let quality = item.quality {
                        clarity[item.id] = quality.frames.first { $0.frame == quality.representative }?.clarity
                    }
                }
            }
            let last = cursor == nil ? nil : loaded.last?.day
            let complete = loaded.filter { $0.day != last }
            archivedSelections = Set(loaded.filter { $0.kind == "event" && $0.title?.hasPrefix(NativeHighlight.prefix) == true }
                .flatMap { $0.media_ids ?? [] })
            let scores = clarity
            let suggestions = await Task.detached(priority: .userInitiated) {
                NativeHighlight.stories(complete, clarity: scores)
            }.value
            guard !Task.isCancelled, scope == session.cacheScope else { return }
            archive = loaded
            next = cursor
            draftPlans = suggestions
            updatePlans()
            error = ""
        } catch { if !Task.isCancelled { self.error = friendly(error) } }
    }

    func loadHistory(more: Bool = false) async {
        guard !loadingHistory, session.isAdmin, !more || nextHistoryPage != nil else { return }
        loadingHistory = true
        defer { loadingHistory = false }
        let scope = session.cacheScope
        do {
            let page = more ? (nextHistoryPage ?? 1) : 1
            let events: NativeTimelinePage = try await session.get("/events?page_size=100&page=\(page)", refresh: true)
            guard !Task.isCancelled, scope == session.cacheScope else { return }
            // A new diary can be dated years ago, outside the first history page.
            var rows = more ? saved : [justSaved].compactMap { $0 }
            if !more { justSaved = nil }
            var seen = Set(rows.map(\.id))
            rows += events.items.filter { $0.title?.hasPrefix(NativeHighlight.prefix) == true && seen.insert($0.id).inserted }
            saved = rows
            nextHistoryPage = page * 100 < events.total ? page + 1 : nil
            updatePlans()
            historyError = ""
        } catch { if !Task.isCancelled { historyError = friendly(error) } }
    }

    func save(_ story: NativeHighlight, selection: Set<Int>, name: String, allowSharing: Bool) async throws {
        guard !saving, session.isAdmin else { throw NativeAPIError(status: 403, message: "请使用管理员账号整理。") }
        let chosen = story.shots.filter { selection.contains($0.id) }
        let title = NativeHighlight.prefix + name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = chosen.first, chosen.count == selection.count, chosen.count <= 1000,
              title.count > NativeHighlight.prefix.count, title.unicodeScalars.count <= 255 else {
            throw NativeAPIError(status: 422, message: "请填写精选名称，并选择 1 至 1000 项。")
        }
        saving = true
        defer { saving = false }
        let scope = session.cacheScope
        let day = story.day
        let matches: NativeTimelinePage = try await session.get(nativeQueryPath("/timeline", [
            URLQueryItem(name: "start", value: day + "T00:00:00"),
            URLQueryItem(name: "end", value: day + "T23:59:59.999999"),
            URLQueryItem(name: "q", value: NativeHighlight.prefix),
            URLQueryItem(name: "page_size", value: "100")
        ]), refresh: true)
        guard !Task.isCancelled, scope == session.cacheScope else { throw CancellationError() }
        if let existing = matches.items.first(where: {
            $0.kind == "event" && $0.title?.hasPrefix(NativeHighlight.prefix) == true && Set($0.media_ids ?? []) == selection
        }) {
            saved = [existing] + saved.filter { $0.id != existing.id }
        } else {
            let start = chosen.compactMap { shot -> String? in
                guard shot.media.time_unknown != true, let date = shot.media.taken_at_local,
                      date.hasPrefix(day), date.count >= 19 else { return nil }
                return String(date.prefix(19))
            }.first ?? day + "T00:00:00"
            let result: NativeTimelineItem = try await session.post("/events", json: [
                "title": title, "start_at": start, "content": "",
                "media_ids": chosen.map(\.id), "cover_media_id": first.id,
                "share_allowed": allowSharing && !chosen.contains { $0.media.sharingLocked }
            ])
            guard scope == session.cacheScope else { throw CancellationError() }
            saved = [result] + saved.filter { $0.id != result.id }
        }
        justSaved = saved.first
        updatePlans()
    }
}
