import SwiftUI

struct NativeAISearch: View {
    private enum PageFailure {
        case page(Int, String)
        case expired
    }

    @ObservedObject var store: NativeTimelineStore
    let onUpdated: () -> Void
    @State private var location: NativeAlbumRoute?
    @State private var showingFilters = false
    @State private var wordsOnly = false
    @State private var uploadDecision: Bool?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var queryFocused: Bool
    @State private var query = ""
    @State private var filters: NativeTimelineFilterSelection
    @State private var status: NativeSearchStatus?
    @State private var statusRefresh = 0
    @State private var selected: NativeTimelineItem?
    @State private var diary: NativeTimelineItem?
    @State private var request: NativeKeywordQuery?
    @State private var feed = NativeSearchFeed()
    @State private var results: NativeSearchResults?
    @State private var searchTask: Task<Void, Never>?
    @State private var stage = "waiting"
    @State private var searchFailure: String?
    @State private var interrupted = false
    @State private var pageTask: Task<Void, Never>?
    @State private var pageFailure: PageFailure?
    @State private var textTask: Task<Void, Never>?
    @State private var textCursor: String?
    @State private var textFailure: String?
    @State private var textTotal = 0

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
    private var historyKey: NativeInputHistory.Key { .account(.sceneSearch, scope: store.session.cacheScope) }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { term.unicodeScalars.count > 200 }
    private var busy: Bool { searchTask != nil || textTask != nil }
    private var hasMore: Bool { textCursor != nil || results?.nextPage != nil }
    private var hasScope: Bool { filters.hasFilters }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            if uploadDecision == nil || hasScope || request != nil || wordsOnly {
                controls
            }
            if tooLong { Text("搜索描述最多 200 字。").font(.footnote).foregroundStyle(NativeTheme.inputError) }
            if request != nil {
                grid
            } else {
                home
            }
        }
        .background(NativeTheme.background)
        .tint(NativeTheme.accent)
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if hasScope {
                    Button("清空筛选", action: clearFilters)
                        .accessibilityIdentifier("search-clear-filters")
                }
                Button { queryFocused = false; showingFilters = true } label: {
                    Image(systemName: hasScope ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("搜索筛选").accessibilityValue(scopeText(filters))
            }
        }
        .albumDestination($location, session: store.session)
        .task {
            if store.profiles.isEmpty { await store.loadProfiles() }
        }
        .task(id: statusRefresh) {
            if let value: NativeSearchStatus = try? await store.session.get("/ai-search/status", refresh: true) {
                status = value
            }
        }
        .onChange(of: query) { _ in
            if term != request?.term { resetSearch() }
        }
        .onChange(of: store.session.cacheScope) { _ in resetSearch(); query = "" }
        .onDisappear {
            if selected == nil && diary == nil && location == nil && !showingFilters {
                if busy || pageTask != nil { interrupted = true }
                cancelTasks()
            }
        }
        .sheet(isPresented: $showingFilters) {
            NativeTimelineFilters(store: store, filters: filters, dateTitle: "归档日期", showsRestriction: true,
                                  showsBatch: true, clearApplied: hasScope ? { clearFilters() } : nil) { selection in
                guard filters != selection || uploadDecision == nil else { return }
                filters = selection
                uploadDecision = true
                runSelection()
            }
            .task { await store.loadProfiles() }
            .task { await store.loadUploaders() }
        }
        .sheet(item: $diary) { row in
            NativeDiaryPreview(session: store.session, initial: row, profiles: store.profiles, onChanged: refresh)
        }
        .fullScreenCover(item: $selected) { item in
            NativeMediaCollection(session: store.session, initial: item, items: feed.items.filter { $0.kind != "event" },
                profiles: store.profiles, onSaved: refresh, onDeleted: { deleted in
                    selected = nil
                    feed.remove(deleted)
                    refresh()
                }, initialPlaybackSeconds: item.search_hit_seconds)
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("搜人物、地点、画面或日记", text: $query, prompt: NativeTheme.inputPrompt("搜人物、地点、画面或日记"))
                .focused($queryFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { submit() }
                .accessibilityIdentifier("memory-search-input")
            if !query.isEmpty || request != nil {
                Button {
                    query = ""; resetSearch(); queryFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 13)
        .frame(minHeight: 46)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 15))
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let searchFailure { Text(searchFailure).foregroundStyle(NativeTheme.inputError).font(.subheadline) }
                NativeSearchHistory(key: historyKey, term: term) { value in choose(value) }
                if let status, !status.enabled || status.indexed == 0 {
                    HStack {
                        Text(status.enabled ? "画面正在整理中，仍可搜人物和文字。" : "智能搜索未启用，仍可搜文字或按人物筛选。")
                            .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        Spacer()
                        Button("重新检查") { statusRefresh += 1 }.font(.subheadline).frame(minHeight: 44)
                    }
                }
                let people = store.profiles.filter {
                    $0.status != "deleted" && (term.isEmpty || [$0.name, $0.nickname, $0.relationship ?? ""].contains { $0.localizedStandardContains(term) })
                }
                if !people.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        Text("人物与宠物").font(.headline).accessibilityAddTraits(.isHeader)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(people) { profile in
                                    Button {
                                        query = ""
                                        filters.selected = [profile.id]
                                        runSelection()
                                    } label: {
                                        VStack(spacing: 6) {
                                            NativeFamilyAvatar(session: store.session, mediaID: profile.avatar_media_id,
                                                name: profile.displayName, pet: profile.isPet, color: profile.portraitColor, size: 60)
                                            Text(profile.displayName).font(.subheadline).lineLimit(1)
                                        }.frame(width: dynamicTypeSize.isAccessibilitySize ? 114 : 76)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("查看\(profile.displayName)的照片和视频")
                                    .accessibilityIdentifier("search-person-\(profile.id)")
                                }
                            }
                        }
                    }
                }
                if term.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("常用分类").font(.headline).accessibilityAddTraits(.isHeader)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                category("视频", "video") { selectType("video") }
                                category("实况", "livephoto") { selectType("live_photo") }
                                category("自拍", "camera.rotate") { choose("自拍") }
                                category("风景", "mountain.2") { choose("风景") }
                            }
                        }
                    }
                    NativeSearchDiscover(session: store.session, items: store.items) { value in choose(value) }
                } else {
                    Button {
                        submit()
                    } label: {
                        Label("搜索“\(term)”", systemImage: "magnifyingglass")
                            .lineLimit(2).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(tooLong)
                }
                if status?.enabled != false && !wordsOnly {
                    Button { wordsOnly = true } label: { Label("只搜文字", systemImage: "text.magnifyingglass") }
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func category(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).font(.subheadline.weight(.medium))
                .padding(.horizontal, 13).frame(minHeight: 44)
                .background(NativeTheme.accent.opacity(0.09), in: Capsule())
        }.buttonStyle(.plain)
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

    private var statusLine: String {
        let count = feed.items.count
        if interrupted { return count > 0 ? "已显示 \(count) 项 · 已停止" : "搜索已停止" }
        if !busy && (textFailure != nil || searchFailure != nil || pageFailure != nil) {
            return count > 0 ? "已显示 \(count) 项 · 未完成" : "搜索未完成"
        }
        if count > 0 {
            if busy { return "已找到 \(count) 项 · 正在查找更多" }
            if textTotal == 0, let total = results?.total { return "\(max(count, total)) 项" }
            if results?.total ?? 0 == 0 && textTotal > 0 { return "\(textTotal) 项" }
            return hasMore ? "已显示 \(count) 项" : "\(count) 项"
        }
        if !busy { return "没有找到相关内容" }
        return stage == "matching" ? "正在查找相关画面" : "正在搜索"
    }

    private struct NextPage: Equatable {
        let scene: Int?
        let cursor: String?
    }

    private var grid: some View {
        let next = hasMore ? NextPage(scene: results?.nextPage, cursor: textCursor) : nil
        let lastID = feed.items.last?.stableID
        return ScrollView {
            LazyVGrid(columns: NativeAlbumPhoto.columns(for: dynamicTypeSize), spacing: 3) {
                Section {
                    ForEach(feed.items, id: \.stableID) { item in
                        resultTile(item)
                            // A whole page can overlap the other source. Keep paging
                            // even if the last visible tile has the same identity.
                            .task(id: item.stableID == lastID ? next : nil) {
                                guard !Task.isCancelled, item.stableID == lastID, next != nil else { return }
                                loadMore()
                            }
                    }
                } header: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        Text(statusLine).font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("search-progress")
                            .layoutPriority(1)
                        if let inferred = results?.filters.map(inferredText), !inferred.isEmpty {
                            Text(inferred).font(.caption).foregroundStyle(NativeTheme.secondaryText).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if busy {
                            Button("停止") { cancelTasks(); interrupted = true }
                                .font(.subheadline).frame(minWidth: 44, minHeight: 44).fixedSize()
                        } else if interrupted || searchFailure != nil || textFailure != nil {
                            Button(interrupted ? "继续搜索" : "重试") { resumeSearch() }
                                .font(.subheadline).frame(minWidth: 44, minHeight: 44).fixedSize()
                                .accessibilityIdentifier("search-resume")
                        }
                    }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 12)
                } footer: {
                    footer
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollDismissesKeyboard(.interactively)
        .id(request?.id)
    }

    @ViewBuilder private func resultTile(_ item: NativeTimelineItem) -> some View {
        if item.kind == "event" {
            Button { diary = item } label: {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("日记", systemImage: "book").font(.caption).foregroundStyle(NativeTheme.accent)
                            Text(item.label).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading).lineLimit(3)
                            Spacer(minLength: 0)
                            Text(item.day).font(.caption2).foregroundStyle(NativeTheme.secondaryText)
                        }.padding(10)
                    }
                    .background(NativeTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain).accessibilityIdentifier("search-diary-\(item.id)")
        } else {
            Button { selected = item } label: {
                NativeAlbumPhoto(session: store.session, item: item, file: item.primary)
                    .overlay(alignment: .topTrailing) {
                        if let restriction = item.privacyRestriction {
                            NativeMediaPrivacyBadge(restriction: restriction).padding(5).accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let seconds = item.search_hit_seconds {
                            Text("▶ " + Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                                .font(.caption2.weight(.medium)).monospacedDigit()
                                .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 4)
                                .background(Color.black.opacity(0.58), in: Capsule()).padding(5)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("scene-result-\(item.id)")
            .accessibilityLabel("查看\(Self.mediaNames[item.media_type ?? ""] ?? "影像") \(item.label) \(item.day)")
            .accessibilityValue(item.mediaAccessibilityValue)
            .accessibilityAction(named: "在时间线查看") { location = .archive(item) }
            .contextMenu {
                Button { location = .archive(item) } label: { Label("在时间线查看", systemImage: "scope") }
                Text([item.day, item.owner_name].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if !busy && feed.items.isEmpty && !interrupted && searchFailure == nil && textFailure == nil {
                Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).padding(.top, 30)
                Text("换个描述，或试试放宽筛选范围。").font(.subheadline)
            }
            if let textFailure {
                Text(textFailure).foregroundStyle(NativeTheme.inputError)
                Button("重试文字查找") { loadWords() }.frame(minHeight: 44)
            }
            if let searchFailure {
                Text(searchFailure).foregroundStyle(NativeTheme.inputError)
                Button("重试画面搜索") { loadScenes() }.frame(minHeight: 44)
            }
            if let pageFailure {
                switch pageFailure {
                case let .page(number, detail):
                    Text(detail).foregroundStyle(NativeTheme.inputError)
                    Button("重试加载") { loadPage(number) }.frame(minHeight: 44)
                case .expired:
                    Text("搜索结果已过期")
                    Button("重新搜索") { submit(recordHistory: false) }.frame(minHeight: 44)
                }
            }
            if pageTask != nil || textTask != nil && !feed.items.isEmpty {
                ProgressView().tint(NativeTheme.accent)
            }
            if let next = results?.nextPage, pageFailure == nil, pageTask == nil, !interrupted {
                Button("加载更多画面") { loadPage(next) }
                    .frame(minHeight: 44)
            }
            if textCursor != nil, textFailure == nil, textTask == nil, !interrupted {
                Button("加载更多匹配") { loadWords() }
                    .frame(minHeight: 44)
            }
        }
        .font(.subheadline)
        .foregroundStyle(NativeTheme.secondaryText)
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .padding(10)
    }

    private func loadMore() {
        guard !interrupted else { return }
        if let page = results?.nextPage, pageFailure == nil { loadPage(page) }
        if textCursor != nil && textFailure == nil { loadWords() }
    }

    private func cancelTasks() {
        searchTask?.cancel(); searchTask = nil
        pageTask?.cancel(); pageTask = nil
        textTask?.cancel(); textTask = nil
    }

    private func resetSearch() {
        cancelTasks()
        request = nil
        results = nil; feed = NativeSearchFeed()
        textTotal = 0; textCursor = nil
        textFailure = nil; searchFailure = nil; pageFailure = nil
        interrupted = false
    }

    private func confirmScenes(_ items: [NativeTimelineItem]) {
        feed.finishScenes(items)
        if let selected, !feed.items.contains(where: { $0.stableID == selected.stableID }) {
            self.selected = nil
        }
    }

    private func loadPage(_ page: Int) {
        guard let results, let request, pageTask == nil, !interrupted else { return }
        pageFailure = nil
        pageTask = Task {
            defer { if !Task.isCancelled { pageTask = nil } }
            do {
                let value: NativeSearchPage = try await store.session.get("/ai-search/results/\(results.searchID)?page=\(page)", refresh: true)
                guard !Task.isCancelled, self.request?.id == request.id, value.search_id == results.searchID else { return }
                self.results?.append(value)
                if value.page == 1 { confirmScenes(value.items) }
                else { feed.insert(value.items, scene: true) }
            } catch {
                if !Task.isCancelled {
                    pageFailure = (error as? NativeAPIError)?.status == 410 ? .expired : .page(page, friendly(error))
                }
            }
        }
    }

    private func loadWords() {
        guard let request, textTask == nil, !interrupted else { return }
        let cursor = textCursor
        textFailure = nil
        textTask = Task {
            defer { if !Task.isCancelled { textTask = nil } }
            do {
                let page: NativeTimelinePage = try await store.session.get(request.path(cursor: cursor), refresh: true)
                guard !Task.isCancelled, self.request?.id == request.id else { return }
                textTotal = page.total
                textCursor = page.next_cursor
                feed.insert(page.items, scene: false)
            } catch {
                if !Task.isCancelled { textFailure = friendly(error) }
            }
        }
    }

    private func choose(_ value: String) {
        query = value
        submit()
    }

    private func refresh() {
        onUpdated()
        submit(recordHistory: false)
    }

    private func runSelection() {
        if term.isEmpty && !hasScope { resetSearch() }
        else { submit(recordHistory: false) }
    }

    private func selectType(_ kind: String) {
        filters.mediaType = kind
        runSelection()
    }

    private func submit(recordHistory: Bool = true) {
        guard !tooLong, !term.isEmpty || hasScope else { return }
        if uploadDecision == nil { searchFailure = "请先选择如何使用上传日期范围。"; return }
        if filters.useDateRange && filters.start > filters.end {
            searchFailure = "年份和日期没有交集，请调整归档日期。"
            return
        }
        let submitted = term, scope = filters
        let smart = !submitted.isEmpty && !wordsOnly && status?.enabled != false
        if busy, request?.term == submitted, request?.scope == scope, request?.includeDescriptions == smart {
            queryFocused = false
            return
        }
        let lookup = NativeKeywordQuery(term: submitted, scope: scope, includeDescriptions: smart)
        if recordHistory && !submitted.isEmpty { NativeInputHistory.shared.record(submitted, for: historyKey) }
        queryFocused = false
        resetSearch()
        request = lookup
        loadWords()
        loadScenes()
    }

    // Keep the feed and its scroll identity when only one source needs a retry.
    private func resumeSearch() {
        let wasStopped = interrupted
        interrupted = false
        if textFailure != nil || wasStopped && (textCursor != nil || textTotal == 0) { loadWords() }
        if searchFailure != nil || wasStopped && results == nil { loadScenes() }
        if wasStopped, let page = results?.nextPage { loadPage(page) }
    }

    private func loadScenes() {
        guard let lookup = request, lookup.includeDescriptions, searchTask == nil, !interrupted else { return }
        let submitted = lookup.term, scope = lookup.scope
        stage = "waiting"
        searchFailure = nil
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
                let (completion, items) = try await store.session.searchMemories(body, onStage: { value in
                    if !Task.isCancelled, request?.id == lookup.id { stage = value }
                }, onResult: { (item: NativeTimelineItem) in
                    if !Task.isCancelled, request?.id == lookup.id { feed.insert([item], scene: true) }
                })
                guard !Task.isCancelled, request?.id == lookup.id else { return }
                confirmScenes(items)
                results = NativeSearchResults(query: submitted, firstPage: NativeSearchPage(completion, items: items))
            } catch {
                if !Task.isCancelled { searchFailure = friendly(error) }
            }
        }
    }
}

private extension NativeAISearch {
    var controls: some View {
        VStack(alignment: .leading, spacing: 4) {
            if uploadDecision == nil {
                Text("是否把之前的上传日期范围用作归档日期？").font(.subheadline)
                HStack {
                    Button("用作归档范围") { uploadDecision = true; runSelection() }
                    Button("不限日期") { uploadDecision = false; remove { $0.useDateRange = false } }
                }.buttonStyle(.bordered)
            } else if store.usesUploadOrder {
                Text("按归档日期搜索").font(.footnote).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(["", "photo", "video", "live_photo"], id: \.self) { key in
                        let active = filters.mediaType == key
                        Button { selectType(key) } label: {
                            Text(Self.mediaNames[key] ?? "全部")
                                .font(.subheadline.weight(active ? .semibold : .regular))
                                .foregroundStyle(active ? NativeTheme.accent : NativeTheme.secondaryText)
                                .padding(.horizontal, 13).frame(height: 34)
                                .background(active ? NativeTheme.accent.opacity(0.12) : Color.clear, in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                    if status?.enabled != false {
                        Button { wordsOnly.toggle(); if request != nil { runSelection() } } label: {
                            Label("只搜文字", systemImage: wordsOnly ? "checkmark.circle.fill" : "circle")
                                .font(.subheadline).frame(minHeight: 44)
                        }.accessibilityAddTraits(wordsOnly ? .isSelected : [])
                    }
                }
            }
            if filters.useDateRange || filters.uploaderID != nil || !filters.selected.isEmpty || filters.restriction != nil || !filters.batchName.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if filters.useDateRange {
                            chip(NativeDay.string(filters.start) + " 至 " + NativeDay.string(filters.end)) { $0.useDateRange = false }
                        }
                        if let owner = filters.uploaderID {
                            chip(store.uploaders.first { $0.id == owner }?.displayName ?? "已选上传人") { $0.uploaderID = nil }
                        }
                        ForEach(filters.selected.sorted(), id: \.self) { id in
                            chip(store.profiles.first { $0.id == id }?.displayName ?? "已选档案") { $0.selected.remove(id) }
                        }
                        if let value = filters.restriction { chip(value.label) { $0.restriction = nil } }
                        if !filters.batchName.isEmpty { chip(filters.batchName) { $0.batchName = "" } }
                    }
                }
            }
        }.padding(.horizontal, 16)
    }

    func chip(_ text: String, change: @escaping (inout NativeTimelineFilterSelection) -> Void) -> some View {
        Button { remove(change) } label: {
            HStack(spacing: 6) { Text(text); Image(systemName: "xmark.circle.fill") }
                .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 34)
                .background(NativeTheme.accent.opacity(0.09), in: Capsule()).frame(minHeight: 44)
        }.accessibilityLabel("移除筛选 " + text)
    }

    func clearFilters() {
        remove { $0.reset() }
    }

    func remove(_ change: (inout NativeTimelineFilterSelection) -> Void) {
        change(&filters)
        if !filters.useDateRange { uploadDecision = true }
        runSelection()
    }
}

private struct NativeSearchHistory: View {
    let key: NativeInputHistory.Key
    let term: String
    let choose: (String) -> Void
    @ObservedObject private var history = NativeInputHistory.shared

    var body: some View {
        let entries = history.entries(for: key).filter { term.isEmpty || $0 != term && $0.localizedStandardContains(term) }
        if !entries.isEmpty {
            VStack(spacing: 1) {
                HStack {
                    Text("最近搜索").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("清空") { history.clear(key) }
                        .font(.subheadline).frame(minWidth: 44, minHeight: 44).accessibilityLabel("清空搜索历史")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(entries, id: \.self) { value in
                            Button { choose(value) } label: {
                                Label(value, systemImage: "clock")
                                    .font(.subheadline).lineLimit(1).frame(maxWidth: 240)
                                    .padding(.horizontal, 12).frame(minHeight: 36)
                                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                                    .frame(minHeight: 44)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct NativeSearchDiscover: View {
    let session: NativeSession
    let items: [NativeTimelineItem]
    let choose: (String) -> Void
    @Environment(\.dynamicTypeSize) private var size

    // Use the currently visible album contents. Avoid speculative AI calls or invented totals.
    private var cards: [(label: String, item: NativeTimelineItem)] {
        var seen = Set<String>()
        var covers: [(String, NativeTimelineItem)] = []
        for item in items.prefix(120) where item.kind == "media" && item.primary != nil {
            let values = [item.batch_name, item.location_name, item.tags?.first, item.title]
            if let label = values.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty && $0.count <= 24 && !seen.contains($0) }) {
                covers.append((label, item))
                seen.insert(label)
                if covers.count == 4 { break }
            }
        }
        return covers
    }

    var body: some View {
        let suggestions = cards
        VStack(alignment: .leading, spacing: 10) {
            Text(suggestions.isEmpty ? "试试这样搜" : "探索回忆").font(.headline).accessibilityAddTraits(.isHeader)
            if suggestions.isEmpty {
                ForEach(["小狗在草地上奔跑", "吹生日蜡烛的视频", "去年夏天在海边玩沙"], id: \.self) { example in
                    Button { choose(example) } label: {
                        Label(example, systemImage: "arrow.up.left").font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.buttonStyle(.plain)
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: size.isAccessibilitySize ? 1 : 2), spacing: 9) {
                    ForEach(suggestions, id: \.label) { entry in
                        Button { choose(entry.label) } label: {
                            Color(uiColor: .secondarySystemBackground)
                                .aspectRatio(1.42, contentMode: .fit)
                                .overlay {
                                    if let file = entry.item.primary {
                                        GeometryReader { area in
                                            NativeMediaImage(session: session, mediaID: entry.item.id, fileID: file.id,
                                                contentMode: .fill, showsStatus: false)
                                                .frame(width: area.size.width, height: area.size.height).clipped()
                                        }
                                    }
                                }
                                .overlay {
                                    LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
                                }
                                .overlay(alignment: .bottomLeading) {
                                    Text(entry.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        .foregroundStyle(.white).padding(11)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 13))
                        }.buttonStyle(.plain).accessibilityLabel("搜索" + entry.label)
                    }
                }
            }
        }
    }
}

private struct NativeKeywordQuery {
    let id = UUID()
    let term: String
    let scope: NativeTimelineFilterSelection
    let includeDescriptions: Bool

    func path(cursor: String?) -> String {
        var params = [URLQueryItem(name: "q", value: term), URLQueryItem(name: "page_size", value: "20")]
        func add(_ key: String, _ value: String) { params.append(URLQueryItem(name: key, value: value)) }
        if includeDescriptions { add("include_search_text", "true") }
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
