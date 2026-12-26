import SwiftUI

struct NativeAISearch: View {
    private enum PageFailure {
        case page(Int, String)
        case expired
    }

    @ObservedObject var store: NativeTimelineStore
    let onUpdated: () -> Void
    @State private var location: NativeTimelineItem?
    @State private var words: NativeKeywordQuery?
    @State private var wordsOnly = false
    @State private var uploadDecision: Bool?
    @State private var wordMedia: Set<Int> = []
    @NativeDismiss private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var queryFocused: Bool
    @State private var query = ""
    @State private var searchPresented = false
    @State private var filters: NativeTimelineFilterSelection
    @State private var showingFilters = false
    @State private var status: NativeSearchStatus?
    @State private var statusRefresh = 0
    @State private var results: NativeSearchResults?
    @State private var streamedItems: [NativeTimelineItem] = []
    @State private var searchRevision = 0
    @State private var resultScope: NativeTimelineFilterSelection?
    @State private var selected: NativeTimelineItem?
    @State private var searchTask: Task<Void, Never>?
    @State private var stage = "waiting"
    @State private var searchFailure: String?
    @State private var pageTask: Task<Void, Never>?
    @State private var pageFailure: PageFailure?

    init(store: NativeTimelineStore, onUpdated: @escaping () -> Void) {
        self.store = store
        self.onUpdated = onUpdated
        var initial = NativeTimelineFilterSelection(store: store, restriction: store.restriction, batchName: store.batchName)
        if let year = store.year, let first = NativeDay.date("\(year)-01-01"),
                  let last = NativeDay.date("\(year)-12-31") {
            initial.start = initial.useDateRange ? max(first, initial.start) : first
            initial.end = initial.useDateRange ? min(last, initial.end) : last
            initial.useDateRange = true
        }
        _filters = State(initialValue: initial)
        _uploadDecision = State(initialValue: store.usesUploadOrder && initial.useDateRange ? nil : true)
    }

    private static let mediaNames = ["photo": "照片", "video": "视频", "live_photo": "实况"]
    private static let progressTint = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.69, green: 0.79, blue: 0.68, alpha: 1)
            : UIColor(red: 0.30, green: 0.42, blue: 0.33, alpha: 1)
    })
    private var historyKey: NativeInputHistory.Key { .account(.sceneSearch, scope: store.session.cacheScope) }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { term.unicodeScalars.count > 200 }
    private var busy: Bool { searchTask != nil }
    private var canSearch: Bool { !busy && !term.isEmpty && !tooLong }
    private var stageLabel: String {
        switch stage {
        case "understanding": "正在理解描述"
        case "matching": "正在匹配影像"
        default: "正在准备搜索"
        }
    }

    var body: some View {
        NavigationStack {
            searchableContent
                .onSubmit(of: .search) { submit() }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if showsCloseButton {
                            Button("关闭搜索页", systemImage: "xmark") { dismiss() }
                                .labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        Text(scopeText(filters))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索筛选", systemImage: "line.3.horizontal.decrease") {
                            queryFocused = false
                            showingFilters = true
                        }
                        .disabled(busy)
                        .accessibilityValue(scopeText(filters))
                    }
                }
        }
        .task {
            searchPresented = true
        }
        .onChange(of: searchPresented) { presented in
            if #available(iOS 26.0, *), !presented, selected == nil, location == nil, !showingFilters, words == nil { dismiss() }
        }
        .onChange(of: query) { value in
            searchFailure = nil
            guard value.isEmpty else { return }
            stopSearch()
            cancelPageLoad()
            results = nil
            streamedItems = []
            words = nil; wordMedia = []
            resultScope = nil
            pageFailure = nil
        }
        .task(id: statusRefresh) {
            if let value: NativeSearchStatus = try? await store.session.get("/ai-search/status", refresh: true) {
                status = value
            }
        }
        .onDisappear { stopSearch(); cancelPageLoad() }
        .nativeSheet(isPresented: $showingFilters) {
            NativeTimelineFilters(store: store, filters: filters, dateTitle: "归档日期", showsRestriction: true, showsBatch: true) { selection in
                guard filters != selection else { return }
                filters = selection; uploadDecision = true
                if canSearch { submit(recordHistory: false) }
            }
            .task { await store.loadProfiles() }
            .task { await store.loadUploaders() }
        }
        .fullScreenCover(item: $selected) { item in
            NativeMediaCollection(session: store.session, initial: item, items: (results?.items ?? []) + streamedItems,
                profiles: store.profiles, onSaved: {
                    onUpdated()
                    if let results { repeatSearch(results) }
                }, onDeleted: { deleted in
                    selected = nil
                    onUpdated()
                    streamedItems.removeAll { $0.id == deleted.id }
                    results?.remove(deleted.id)
                    cancelPageLoad()
                    if let page = results?.page { loadPage(page) }
                }, onLocate: { current in selected = nil; location = current },
                initialPlaybackSeconds: item.search_hit_seconds)
        }
        .fullScreenCover(item: $location) { item in
            NativeSearchArchive(session: store.session, initial: item)
        }
    }

    private var showsCloseButton: Bool {
        if #available(iOS 26.0, *) { return !searchPresented }
        return true
    }

    @ViewBuilder
    private var searchableContent: some View {
        if #available(iOS 26.0, *) {
            content
                .searchable(text: $query, isPresented: $searchPresented, placement: .toolbar, prompt: "搜画面、标题、地点或日记")
                .searchFocused($queryFocused)
                .searchPresentationToolbarBehavior(.avoidHidingContent)
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
        } else if #available(iOS 17.0, *) {
            content.searchable(text: $query, isPresented: $searchPresented,
                               placement: .navigationBarDrawer(displayMode: .always), prompt: "搜画面、标题、地点或日记")
        } else {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜画面、标题、地点或日记")
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                controls
                if tooLong {
                    Text("搜索描述最多 200 字。")
                        .font(.footnote).foregroundStyle(NativeTheme.inputError)
                }
                if !busy && searchFailure == nil && (queryFocused || words == nil && results == nil && streamedItems.isEmpty) {
                    NativeRecentSearches(key: historyKey, matching: query) { value in
                        query = value
                        submit()
                    }
                }
                if let words {
                    NativeKeywordResults(store: store, request: words, sceneIDs: Set(((results?.items ?? []) + streamedItems).map(\.id)),
                                         wordIDs: $wordMedia, locate: { location = $0 }, onUpdated: onUpdated).id(words.id)
                }
                if let searchFailure {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(searchFailure, systemImage: "exclamationmark.circle")
                            .foregroundStyle(NativeTheme.inputError).font(.subheadline)
                        Button("重试搜索") { submit() }.buttonStyle(.bordered)
                            .disabled(!canSearch)
                    }
                }
                if busy || results != nil || !streamedItems.isEmpty {
                    resultsContent(results)
                } else if searchFailure == nil && words == nil {
                    suggestions
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .id(searchRevision)
        .background(NativeTheme.background)
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let status, !status.enabled || status.indexed == 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.enabled ? "影像正在准备中" : "智能搜索尚未开启").font(.headline)
                    Text(status.enabled ? "可以先搜完整批次名，画面搜索会随分析进度开放。" : "可以搜索标题、地点、备注、批次和日记。")
                        .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    Button("重新检查") { statusRefresh += 1 }.buttonStyle(NativeActionStyle(compact: true))
                }
            }
            NativeSearchExamples { value in
                query = value
                submit()
            }
        }
    }

    private func scopeText(_ scope: NativeTimelineFilterSelection) -> String {
        var labels = store.profiles.filter { scope.selected.contains($0.id) }.map(\.label)
        if scope.selected.count > 1 { labels.append(scope.matchAll ? "全部都有" : "任意一位") }
        if labels.isEmpty && !scope.selected.isEmpty { labels.append("已选人物与宠物") }
        if let id = scope.uploaderID { labels.append(store.uploaders.first { $0.id == id }?.displayName ?? "已选上传人") }
        if let label = Self.mediaNames[scope.mediaType] { labels.append(label) }
        if let restriction = scope.restriction { labels.append(restriction.label) }
        if !scope.batchName.isEmpty { labels.append(scope.batchName) }
        if scope.useDateRange { labels.append(NativeDay.string(scope.start) + " 至 " + NativeDay.string(scope.end)) }
        return labels.isEmpty ? "全部影像" : labels.joined(separator: " · ")
    }

    private func inferredText(_ filters: NativeSearchPage.Filters) -> String {
        var labels = filters.profile_ids.compactMap { id in store.profiles.first { $0.id == id }?.label }
        if let kind = filters.media_type, let name = Self.mediaNames[kind] { labels.append(name) }
        if let start = filters.start, let end = filters.end { labels.append(start + " 至 " + end) }
        else if let start = filters.start { labels.append(start + " 起") }
        else if let end = filters.end { labels.append("截至 " + end) }
        return labels.joined(separator: " · ")
    }

    @ViewBuilder private func resultsContent(_ results: NativeSearchResults?) -> some View {
        let items = (results?.items ?? []) + streamedItems
        let total = (results?.total ?? 0) + streamedItems.count
        let receiving = busy && results == nil
        if receiving {
            searchProgress(received: items.count)
            Button("停止搜索", action: stopSearch)
                .buttonStyle(.bordered)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text(total > 0 ? "画面匹配 · \(total) 项" : "未找到画面匹配")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if let results, results.query != term || resultScope != filters, let resultScope {
                    Text("“\(results.query)”  ·  \(scopeText(resultScope))")
                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                }
                if let interpreted = results?.filters.map(inferredText), !interpreted.isEmpty {
                    Text("识别到 \(interpreted)").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                }
                if let results, total == 0 {
                    Text(results.indexed == 0 ? "当前范围暂无已分析的影像，可以调整筛选。" : "试试换个物品、动作或地点，也可以放宽筛选。")
                        .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                }
            }
        }
        if receiving || !items.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 230 : 134), spacing: 12,
                                         alignment: .top)], spacing: 14) {
                ForEach(items, id: \.stableID) { item in resultTile(item) }
                if receiving {
                    ForEach(items.count..<max(items.count, 2), id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 0) {
                            RoundedRectangle(cornerRadius: NativeTimelineThumbnail.cornerRadius)
                                .fill(NativeTheme.secondaryText.opacity(0.10))
                                .aspectRatio(NativeTimelineThumbnail.aspectRatio, contentMode: .fit)
                            Capsule().fill(NativeTheme.secondaryText.opacity(0.15))
                                .frame(width: 66, height: 7).frame(height: 44)
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: items.isEmpty)
        }
        if let results { resultsFooter(results) }
    }

    private func searchProgress(received: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Self.progressTint)
                .frame(width: 44, height: 44)
                .background(Self.progressTint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(received == 0 ? stageLabel : "已找到 \(received) 项回忆")
                    .font(.headline)
                Text(received == 0 ? "找到的影像会陆续显示" : "正在接收这一页的结果")
                    .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !reduceMotion {
                ProgressView().tint(Self.progressTint).accessibilityHidden(true)
            }
        }
        .padding(14)
        .background(NativeTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("search-progress")
    }

    private func resultTile(_ item: NativeTimelineItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { selected = item } label: {
                NativeTimelineThumbnail(session: store.session, item: item, file: item.primary, showsStatus: true)
                    .overlay(alignment: .topTrailing) {
                        if let restriction = item.privacyRestriction {
                            NativeMediaPrivacyBadge(restriction: restriction).padding(7).accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(.borderless).accessibilityLabel("查看\(Self.mediaNames[item.media_type ?? ""] ?? "影像") \(item.label)")
            .accessibilityValue(item.mediaAccessibilityValue).accessibilityHint(item.day)
            if wordMedia.contains(item.id) { Text("也有文字命中").font(.caption).foregroundStyle(.secondary) }
            if let seconds = item.search_hit_seconds {
                Button("从约 " + Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)) + " 播放") {
                    selected = item
                }.font(.caption)
            }
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.day).font(.footnote).monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                    if let uploader = item.owner_name, !uploader.isEmpty {
                        Label(uploader, systemImage: "person.crop.circle").font(.caption2.weight(.medium))
                            .lineLimit(1).accessibilityLabel("上传人，\(uploader)")
                    }
                }
                .foregroundStyle(NativeTheme.secondaryText)
                Spacer(minLength: 0)
                Button { location = item } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("时间线", systemImage: "scope").fixedSize()
                        Image(systemName: "scope")
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(NativeTheme.accent)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).accessibilityLabel("在时间线查看").accessibilityHint(item.label)
            }
        }
    }

    private func resultsFooter(_ results: NativeSearchResults) -> some View {
        VStack(spacing: 8) {
            if pageTask != nil {
                ProgressView("正在加载结果…").tint(NativeTheme.accent)
            } else if let pageFailure {
                switch pageFailure {
                case let .page(page, detail):
                    Text(detail).font(.footnote).foregroundStyle(NativeTheme.inputError)
                    Button("重试加载") { loadPage(page) }.buttonStyle(NativeActionStyle(compact: true))
                case .expired:
                    Text("搜索结果已过期").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                    Button("重新搜索") { repeatSearch(results) }.buttonStyle(NativeActionStyle(compact: true))
                }
            } else if let nextPage = results.nextPage {
                Button("加载更多结果") { loadPage(nextPage) }.buttonStyle(NativeActionStyle(compact: true))
            }
        }
        .frame(maxWidth: .infinity).multilineTextAlignment(.center).disabled(busy)
        .task(id: busy ? nil : results.nextPage) {
            if !busy, pageFailure == nil, let nextPage = results.nextPage { loadPage(nextPage) }
        }
    }

    private func cancelPageLoad() { pageTask?.cancel(); pageTask = nil }
    private func stopSearch() {
        searchTask?.cancel()
        searchTask = nil
    }

    private func loadPage(_ page: Int) {
        guard let searchID = results?.searchID, pageTask == nil else { return }
        pageFailure = nil
        pageTask = Task {
            defer { if !Task.isCancelled { pageTask = nil } }
            do {
                let value: NativeSearchPage = try await store.session.get("/ai-search/results/\(searchID)?page=\(page)", refresh: true)
                try Task.checkCancellation()
                results?.append(value)
            } catch {
                if !Task.isCancelled {
                    pageFailure = (error as? NativeAPIError)?.status == 410 ? .expired : .page(page, friendly(error))
                }
            }
        }
    }

    private func repeatSearch(_ results: NativeSearchResults) {
        query = results.query
        if let resultScope { filters = resultScope }
        submit(recordHistory: false)
    }

    private func submit(recordHistory: Bool = true) {
        guard canSearch else { return }
        if uploadDecision == nil { searchFailure = "请先选择如何使用上传日期范围。"; return }
        if filters.useDateRange && filters.start > filters.end {
            searchFailure = "年份和日期没有交集，请调整归档日期。"
            return
        }
        let submitted = term, scope = filters
        if recordHistory { NativeInputHistory.shared.record(submitted, for: historyKey) }
        queryFocused = false
        cancelPageLoad()
        searchFailure = nil; pageFailure = nil; stage = "waiting"
        results = nil; streamedItems = []; searchRevision += 1
        resultScope = scope
        words = NativeKeywordQuery(term: submitted, scope: scope)
        wordMedia = []
        guard !wordsOnly && status?.enabled != false else { return }
        var body: [String: Any] = ["query": submitted, "child_ids": scope.selected.sorted()]
        if let restriction = scope.restriction { body["restriction"] = restriction.rawValue }
        if !scope.batchName.isEmpty { body["batch_name"] = scope.batchName }
        if scope.selected.count > 1 && scope.matchAll { body["match"] = "all" }
        if let id = scope.uploaderID { body["owner_id"] = id }
        if !scope.mediaType.isEmpty { body["media_type"] = scope.mediaType }
        if scope.useDateRange {
            body["start"] = NativeDay.string(scope.start) + "T00:00:00"
            body["end"] = NativeDay.following(scope.end) + "T00:00:00"
        }
        searchTask = Task {
            defer { if !Task.isCancelled { searchTask = nil } }
            do {
                let (completion, items) = try await store.session.searchMemories(body, onStage: { stage = $0 },
                    onResult: { (item: NativeTimelineItem) in streamedItems.append(item) })
                try Task.checkCancellation()
                results = NativeSearchResults(query: submitted, firstPage: NativeSearchPage(completion, items: items))
                streamedItems = []
            } catch {
                if !Task.isCancelled { searchFailure = friendly(error) }
            }
        }
    }
}

private struct NativeSearchExamples: View {
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("试试这样搜")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            example("小狗在草地上奔跑", symbol: "pawprint")
            Divider().padding(.leading, 32)
            example("吹生日蜡烛的视频", symbol: "birthday.cake")
            Divider().padding(.leading, 32)
            example("去年夏天在海边玩沙", symbol: "sun.max")
        }
        .buttonStyle(.plain)
    }

    private func example(_ text: String, symbol: String) -> some View {
        Button { select(text) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(text).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

private extension NativeAISearch {
    var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if uploadDecision == nil {
                Text("画面和文字搜索按归档日期。是否使用刚才的上传日期范围？").font(.subheadline)
                HStack {
                    Button("用作归档范围") { uploadDecision = true; searchFailure = nil }
                    Button("不限日期") { uploadDecision = false; remove { $0.useDateRange = false } }
                }.buttonStyle(.bordered)
            } else if store.usesUploadOrder {
                Text("画面与文字按归档日期搜索").font(.footnote).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if filters.useDateRange {
                        chip(NativeDay.string(filters.start) + " 至 " + NativeDay.string(filters.end)) { $0.useDateRange = false }
                    }
                    if let owner = filters.uploaderID {
                        chip(store.uploaders.first { $0.id == owner }?.displayName ?? "已选上传人") { $0.uploaderID = nil }
                    }
                    ForEach(filters.selected.sorted(), id: \.self) { id in
                        chip(store.profiles.first { $0.id == id }?.name ?? "已选档案") { $0.selected.remove(id) }
                    }
                    if let title = Self.mediaNames[filters.mediaType] { chip(title) { $0.mediaType = "" } }
                    if let value = filters.restriction { chip(value.label) { $0.restriction = nil } }
                    if !filters.batchName.isEmpty { chip(filters.batchName) { $0.batchName = "" } }
                }
            }.disabled(busy)
            if status?.enabled != false {
                Toggle("只搜文字", isOn: $wordsOnly).font(.subheadline).disabled(busy)
                    .onChange(of: wordsOnly) { _ in if words != nil && canSearch { submit(recordHistory: false) } }
            }
        }
    }

    func chip(_ text: String, change: @escaping (inout NativeTimelineFilterSelection) -> Void) -> some View {
        Button { remove(change) } label: {
            HStack(spacing: 6) { Text(text); Image(systemName: "xmark.circle.fill") }
                .font(.footnote).padding(.horizontal, 10).padding(.vertical, 8)
                .background(NativeTheme.accent.opacity(0.09), in: Capsule())
        }.accessibilityLabel("移除筛选 " + text)
    }

    func remove(_ change: (inout NativeTimelineFilterSelection) -> Void) {
        change(&filters)
        searchFailure = nil
        if !filters.useDateRange { uploadDecision = true }
        if canSearch && words != nil { submit(recordHistory: false) }
    }
}

private struct NativeSearchArchive: View {
    @StateObject private var timeline: NativeTimelineStore
    @Environment(\.dismiss) private var dismiss

    init(session: NativeSession, initial: NativeTimelineItem) {
        _timeline = StateObject(wrappedValue: {
            let result = NativeTimelineStore(session: session)
            result.locate(initial)
            return result
        }())
    }

    var body: some View {
        AnyView(NativeTimelineView(store: timeline, isActive: true, returnToSearch: { dismiss() }, appendToDay: { _ in }))
    }
}

private struct NativeKeywordQuery {
    let id = UUID()
    let term: String
    let scope: NativeTimelineFilterSelection

    func path(cursor: String?) -> String {
        var params = [URLQueryItem(name: "q", value: term), URLQueryItem(name: "page_size", value: "20")]
        func add(_ key: String, _ value: String) { params.append(URLQueryItem(name: key, value: value)) }
        if scope.useDateRange {
            add("start", NativeDay.string(scope.start) + "T00:00:00")
            add("end", NativeDay.following(scope.end) + "T00:00:00")
        }
        if let owner = scope.uploaderID { add("owner_id", String(owner)) }
        if !scope.mediaType.isEmpty { add("media_type", scope.mediaType) }
        if !scope.batchName.isEmpty { add("batch_name", scope.batchName) }
        if let restriction = scope.restriction { add("restriction", restriction.rawValue) }
        for id in scope.selected.sorted() { add("child_id", String(id)) }
        if scope.matchAll { add("match", "all") }
        if let cursor { add("cursor", cursor) }
        return nativeQueryPath("/timeline", params)
    }
}

private struct NativeKeywordResults: View {
    let store: NativeTimelineStore
    let request: NativeKeywordQuery
    let sceneIDs: Set<Int>
    @Binding var wordIDs: Set<Int>
    let locate: (NativeTimelineItem) -> Void
    let onUpdated: () -> Void
    @State private var selected: NativeTimelineItem?
    @State private var diary: NativeTimelineItem?
    @State private var items: [NativeTimelineItem] = []
    @State private var total = 0
    @State private var cursor: String?
    @State private var busy = false
    @State private var error = ""
    @State private var expanded = true
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup("文字命中 · \(total) 项", isExpanded: $expanded) {
                ForEach(items.filter { $0.kind == "event" || !sceneIDs.contains($0.id) }, id: \.stableID) { row in
                    Button {
                        if row.kind == "event" { diary = row } else { selected = row }
                    } label: {
                        HStack {
                            if row.kind == "event" {
                                Image(systemName: "book").font(.title).frame(width: 66)
                            } else {
                                NativeTimelineThumbnail(session: store.session, item: row, file: row.primary).frame(width: 66)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.label).font(.subheadline).lineLimit(2)
                                Text((row.kind == "event" ? "日记 · " : "") + row.day).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle()).padding(.vertical, 4)
                    }.buttonStyle(.plain)
                }
                if !wordIDs.isDisjoint(with: sceneIDs) {
                    Text("重复的影像合并在画面结果中。").font(.footnote).foregroundStyle(.secondary)
                }
                if busy { ProgressView() }
                else if !error.isEmpty {
                    Text(error).foregroundStyle(.red)
                    Button("重试文字查找") { Task { await load(more: cursor != nil) } }
                } else if cursor != nil {
                    Button("更多文字命中") { Task { await load(more: true) } }
                }
            }
            .font(.headline)
        }
        .task { if !loaded { await load() } }
        .nativeSheet(item: $diary) { entry in
            NativeDiaryPreview(session: store.session, initial: entry, profiles: store.profiles, onChanged: refresh)
        }
        .fullScreenCover(item: $selected) { row in
            NativeMediaCollection(session: store.session, initial: row, items: items.filter { $0.kind == "media" },
                                  profiles: store.profiles, onSaved: refresh, onDeleted: { _ in refresh() },
                                  onLocate: { current in selected = nil; locate(current) })
        }
    }
    private func refresh() {
        onUpdated()
        Task { await load() }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true; error = ""
        defer { busy = false }
        do {
            let page: NativeTimelinePage = try await store.session.get(request.path(cursor: more ? cursor : nil), refresh: true)
            guard !Task.isCancelled else { return }
            total = page.total
            items = (more ? items : []) + page.items
            cursor = page.next_cursor
            wordIDs = Set(items.filter { $0.kind == "media" }.map(\.id))
            loaded = true
        } catch { if !Task.isCancelled { self.error = friendly(error) } }
    }
}
