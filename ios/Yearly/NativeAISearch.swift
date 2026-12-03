import SwiftUI

struct NativeAISearch: View {
    private enum PageFailure {
        case page(Int, String)
        case expired
    }

    @ObservedObject var store: NativeTimelineStore
    let onUpdated: () -> Void
    let onLocate: (NativeTimelineItem) -> Void
    @NativeDismiss private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var queryFocused: Bool
    @State private var query = ""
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
    @State private var didFocus = false

    init(store: NativeTimelineStore, onUpdated: @escaping () -> Void, onLocate: @escaping (NativeTimelineItem) -> Void) {
        self.store = store
        self.onUpdated = onUpdated
        self.onLocate = onLocate
        _filters = State(initialValue: NativeTimelineFilterSelection(store: store))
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
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("智能找回忆").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button("关闭") { dismiss() }.buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                }
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .trailing, spacing: 8) { searchField; searchButton }
                } else {
                    HStack(spacing: 8) { searchField; searchButton }
                }
                if tooLong {
                    Text("搜索描述最多 200 字。").font(.footnote).foregroundStyle(NativeTheme.inputError)
                }
                Button {
                    queryFocused = false
                    showingFilters = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(NativeTheme.accent)
                        Text(scopeText(filters)).foregroundStyle(NativeTheme.secondaryText)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text("筛选").fontWeight(.semibold).foregroundStyle(NativeTheme.accent)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).disabled(busy)
                .accessibilityLabel("搜索筛选").accessibilityValue(scopeText(filters))
            }
            .frame(maxWidth: 720).padding(.horizontal, 16).padding(.top, 2)
            .frame(maxWidth: .infinity).background(NativeTheme.surface)
            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !busy && searchFailure == nil && (queryFocused || results == nil && streamedItems.isEmpty) {
                        NativeRecentSearches(key: historyKey, matching: query) { value in
                            query = value
                            submit()
                        }
                    }
                    if let searchFailure {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(searchFailure, systemImage: "exclamationmark.circle")
                                .foregroundStyle(NativeTheme.inputError).font(.subheadline)
                            Button("重试搜索") { submit() }.buttonStyle(NativeActionStyle(compact: true))
                                .disabled(!canSearch)
                        }
                    }
                    if busy || results != nil || !streamedItems.isEmpty {
                        resultsContent(results)
                    } else if searchFailure == nil {
                        suggestions
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .id(searchRevision)
        }
        .background(NativeTheme.background)
        .task {
            guard !didFocus else { return }
            // Wait for the presentation to attach the field to its window.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            didFocus = true
            queryFocused = true
        }
        .task(id: statusRefresh) {
            if let value: NativeSearchStatus = try? await store.session.get("/ai-search/status", refresh: true) {
                status = value
            }
        }
        .onDisappear { stopSearch(); cancelPageLoad() }
        .nativeSheet(isPresented: $showingFilters) {
            NativeTimelineFilters(store: store, filters: filters, dateTitle: "归档日期") { selection in
                guard filters != selection else { return }
                filters = selection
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
                }, onLocate: { current in selected = nil; onLocate(current) })
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(NativeTheme.secondaryText).accessibilityHidden(true)
                .padding(.leading, 12)
            TextField("描述想找的画面", text: $query, prompt: NativeTheme.inputPrompt("描述想找的画面"))
                .textFieldStyle(.plain).focused($queryFocused).submitLabel(.search)
                .autocorrectionDisabled().onSubmit { submit() }
                .onChange(of: query) { _ in searchFailure = nil }
                .frame(maxWidth: .infinity, minHeight: 48)
            if !query.isEmpty {
                Button {
                    stopSearch(); cancelPageLoad()
                    query = ""; results = nil; streamedItems = []; pageFailure = nil; queryFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(NativeTheme.secondaryText)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityLabel("清空搜索")
            }
        }
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .nativeInputSurface(focused: queryFocused, invalid: tooLong)
    }

    @ViewBuilder private var searchButton: some View {
        if busy {
            Button("停止") { stopSearch() }.buttonStyle(NativeActionStyle(compact: true))
        } else {
            Button("搜索") { submit() }.buttonStyle(NativeActionStyle(kind: .primary, compact: true))
                .disabled(!canSearch)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let status, !status.enabled || status.indexed == 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.enabled ? "影像正在准备中" : "智能搜索尚未开启").font(.headline)
                    Text(status.enabled ? "可以先搜完整批次名，画面搜索会随分析进度开放。" : "请联系家庭管理员开启智能搜索。")
                        .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    Button("重新检查") { statusRefresh += 1 }.buttonStyle(NativeActionStyle(compact: true))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("试试这样搜").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
                suggestion("小狗在草地上奔跑", symbol: "pawprint")
                Divider().padding(.leading, 32)
                suggestion("吹生日蜡烛的视频", symbol: "birthday.cake")
                Divider().padding(.leading, 32)
                suggestion("去年夏天在海边玩沙", symbol: "sun.max")
            }
        }
    }

    private func suggestion(_ text: String, symbol: String) -> some View {
        Button {
            query = text
            submit()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 22).foregroundStyle(NativeTheme.accent).accessibilityHidden(true)
                Text(text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.left").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                    .accessibilityHidden(true)
            }
            .font(.body).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.borderless)
    }

    private func scopeText(_ scope: NativeTimelineFilterSelection) -> String {
        var labels = store.profiles.filter { scope.selected.contains($0.id) }.map(\.label)
        if labels.isEmpty && !scope.selected.isEmpty { labels.append("已选人物与宠物") }
        if let id = scope.uploaderID { labels.append(store.uploaders.first { $0.id == id }?.displayName ?? "已选上传人") }
        if let label = Self.mediaNames[scope.mediaType] { labels.append(label) }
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
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text(total > 0 ? "已找到 \(total) 项回忆" : "未找到相关影像")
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
                            RoundedRectangle(cornerRadius: 12)
                                .fill(NativeTheme.secondaryText.opacity(0.10))
                                .aspectRatio(1, contentMode: .fit)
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
        // The search response starts with the scene and appends context on separate lines.
        let context = item.search_description?.split(whereSeparator: \.isNewline) ?? []
        let scene = context.first.map { line in
            let caption = line.hasPrefix("画面：") ? line.dropFirst("画面：".count) : line
            return caption.trimmingCharacters(in: .whitespaces)
        }
        let placePrefix = "拍摄位置："
        let mapPlace = context.first { $0.hasPrefix(placePrefix) }.map { String($0.dropFirst(placePrefix.count)) }
        let place = [item.location_name, item.capture_location, mapPlace].compactMap { $0 }.first { !$0.isEmpty }
        let names = (item.children ?? []).map { $0.nickname.isEmpty ? $0.name : $0.nickname }.joined(separator: "、")
        let tags = (item.tags ?? []).joined(separator: "、")

        return VStack(alignment: .leading, spacing: 0) {
            Button { selected = item } label: {
                NativeTheme.surface.aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let file = item.primary {
                            NativeMediaImage(session: store.session, mediaID: item.id, fileID: file.id)
                        } else {
                            Image(systemName: "photo").font(.title2).foregroundStyle(.tertiary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        if let restriction = item.privacyRestriction {
                            NativeMediaPrivacyBadge(restriction: restriction).padding(6).accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if item.media_type == "video" {
                            NativeVideoBadge(duration: item.videoDuration).padding(6)
                        } else if item.media_type == "live_photo" {
                            Image(systemName: "livephoto")
                                .font(.caption).foregroundStyle(.white).padding(7)
                                .background(.black.opacity(0.55), in: Circle()).padding(6).accessibilityHidden(true)
                        }
                    }
            }
            .buttonStyle(.borderless).accessibilityLabel("查看\(Self.mediaNames[item.media_type ?? ""] ?? "影像") \(item.label)")
            .accessibilityValue(item.mediaAccessibilityValue)
            .accessibilityHint(item.day)
            VStack(alignment: .leading, spacing: 5) {
                if let title = item.title, !title.isEmpty {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                if let scene, !scene.isEmpty, !scene.hasPrefix("批次：") {
                    Text(scene).font(.subheadline)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("画面描述 \(scene)")
                }
                if let remark = item.remark, !remark.isEmpty {
                    Label(remark, systemImage: "text.bubble").font(.footnote).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(NativeTheme.secondaryText)
                        .accessibilityLabel("小记 \(remark)")
                }
                Group {
                    if let place {
                        Label(place, systemImage: "mappin.and.ellipse").accessibilityLabel("地点 \(place)")
                    }
                    if !names.isEmpty {
                        Label(names, systemImage: "person.2").accessibilityLabel("人物与宠物 \(names)")
                    }
                    if !tags.isEmpty {
                        Label(tags, systemImage: "tag").accessibilityLabel("标签 \(tags)")
                    }
                    if let batch = item.batch_name, !batch.isEmpty, batch != item.title {
                        Label(batch, systemImage: "rectangle.stack").accessibilityLabel("批次 \(batch)")
                    }
                }
                .font(.footnote)
                .foregroundStyle(NativeTheme.secondaryText)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
            .padding(.top, 6)
            HStack(spacing: 4) {
                Text(item.day).font(.footnote).foregroundStyle(NativeTheme.secondaryText).monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Button { onLocate(item) } label: {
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
        let submitted = term, scope = filters
        if recordHistory { NativeInputHistory.shared.record(submitted, for: historyKey) }
        queryFocused = false
        cancelPageLoad()
        searchFailure = nil; pageFailure = nil; stage = "waiting"
        results = nil; streamedItems = []; searchRevision += 1
        resultScope = scope
        var body: [String: Any] = ["query": submitted, "child_ids": scope.selected.sorted()]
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
