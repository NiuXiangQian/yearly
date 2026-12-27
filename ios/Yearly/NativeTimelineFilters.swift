import SwiftUI

struct NativeTimelineFilterSelection: Equatable {
    var uploaderID: Int?
    var batchName: String
    var selected: Set<Int>
    var matchAll: Bool
    var mediaType: String
    var restriction: NativeMediaRestriction?
    var useDateRange: Bool
    var start: Date
    var end: Date

    @MainActor init(store: NativeTimelineStore, restriction: NativeMediaRestriction? = nil, batchName: String = "") {
        uploaderID = store.uploaderID
        self.batchName = batchName
        selected = store.selected
        matchAll = store.matchAll
        mediaType = store.mediaType
        self.restriction = restriction
        useDateRange = store.useDateRange
        start = store.startDate
        end = store.endDate
    }

    var hasFilters: Bool {
        uploaderID != nil || !batchName.isEmpty || !selected.isEmpty ||
            !mediaType.isEmpty || restriction != nil || useDateRange
    }

    mutating func reset() {
        uploaderID = nil
        batchName = ""
        selected = []
        matchAll = false
        mediaType = ""
        restriction = nil
        useDateRange = false
    }
}

struct NativeTimelineFilters: View {
    @ObservedObject var store: NativeTimelineStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var filters: NativeTimelineFilterSelection
    private let dateTitle: String
    private let showsRestriction: Bool
    private let showsBatch: Bool
    private let clearApplied: (() -> Void)?
    private let onApply: (NativeTimelineFilterSelection) -> Void
    @State private var uploaderSearch = ""
    @FocusState private var uploaderSearchFocused: Bool
    private var uploaderTerm: String { uploaderSearch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var historyKey: NativeInputHistory.Key { .account(.uploaderSearch, scope: store.session.cacheScope) }

    init(store: NativeTimelineStore, showsBatch: Bool = false) {
        let selection = NativeTimelineFilterSelection(store: store, restriction: store.restriction,
                                                      batchName: showsBatch ? store.batchName : "")
        self.init(store: store, filters: selection, dateTitle: store.usesUploadOrder ? "上传日期" : "归档日期",
                  showsRestriction: true, showsBatch: showsBatch,
                  clearApplied: store.hasFilters ? { store.resetFilters() } : nil) { filters in
            store.uploaderID = filters.uploaderID
            if showsBatch { store.batchName = filters.batchName }
            store.selected = filters.selected
            store.matchAll = filters.matchAll && filters.selected.count > 1
            store.mediaType = filters.mediaType
            store.restriction = filters.restriction
            store.useDateRange = filters.useDateRange
            store.startDate = filters.start
            store.endDate = filters.end
        }
    }

    init(store: NativeTimelineStore, filters: NativeTimelineFilterSelection, dateTitle: String, showsRestriction: Bool = false,
         showsBatch: Bool = false, clearApplied: (() -> Void)?,
         onApply: @escaping (NativeTimelineFilterSelection) -> Void) {
        self.store = store
        self.dateTitle = dateTitle
        self.showsRestriction = showsRestriction
        self.showsBatch = showsBatch
        self.clearApplied = clearApplied
        self.onApply = onApply
        _filters = State(initialValue: filters)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let current = store.profiles.filter { $0.id == store.familyProfileID }
                    if let me = current.first {
                        Button(filters.selected.contains(me.id) ? "移除我" : "有我一起", systemImage: "person.crop.circle.badge.checkmark") {
                            if filters.selected.contains(me.id) { filters.selected.remove(me.id) }
                            else { filters.selected.insert(me.id); filters.matchAll = true }
                        }.buttonStyle(.borderless)
                    }
                    NativeInlineProfilePicker(title: "人物与宠物", session: store.session,
                        profiles: current + store.profiles.filter { $0.id != store.familyProfileID },
                        selection: $filters.selected, currentProfileID: store.familyProfileID,
                        loading: store.profilesLoading, error: store.profilesError,
                        retry: { Task { await store.loadProfiles(refresh: true) } })
                }
                if filters.selected.count > 1 {
                    Section("档案匹配方式") {
                        Picker("档案匹配方式", selection: $filters.matchAll) {
                            Text("任意一位").tag(false)
                            Text("全部都有").tag(true)
                        }.pickerStyle(.segmented)
                    }
                }
                Section("影像") {
                    if dynamicTypeSize.isAccessibilitySize {
                        mediaPicker.pickerStyle(.menu)
                    } else {
                        mediaPicker.pickerStyle(.segmented).frame(minHeight: 44)
                    }
                    if showsRestriction {
                        Picker("权限范围", selection: $filters.restriction) {
                            Text("不限").tag(nil as NativeMediaRestriction?)
                            ForEach(NativeMediaRestriction.allCases.filter { $0 != .adminOnly || store.session.isAdmin }, id: \.self) { restriction in
                                Text(restriction.label).tag(Optional(restriction))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    if showsBatch {
                        NavigationLink {
                            NativeBatchPicker(session: store.session, name: $filters.batchName, allowsAll: true)
                        } label: {
                            LabeledContent {
                                Text(filters.batchName.isEmpty ? "全部" : filters.batchName)
                                    .foregroundStyle(NativeTheme.secondaryText)
                            } label: {
                                Text("上传批次")
                            }
                            .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("timeline-batch-filter")
                    }
                    DisclosureGroup {
                        NativeFilterOption(title: "全部上传人", selected: filters.uploaderID == nil) { filters.uploaderID = nil }
                        if store.uploaders.count > 8 {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass").foregroundStyle(NativeTheme.accent)
                                    .accessibilityHidden(true)
                                TextField("搜索上传人", text: $uploaderSearch, prompt: NativeTheme.inputPrompt("搜索上传人"))
                                    .textFieldStyle(.plain).autocorrectionDisabled()
                                    .focused($uploaderSearchFocused).submitLabel(.search)
                                    .onSubmit {
                                        NativeInputHistory.shared.record(uploaderTerm, for: historyKey)
                                        uploaderSearchFocused = false
                                    }
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 48)
                            .nativeInputSurface(focused: uploaderSearchFocused)
                            if uploaderSearchFocused && uploaderTerm.isEmpty {
                                NativeRecentSearches(key: historyKey) { value in
                                    uploaderSearch = value
                                    NativeInputHistory.shared.record(value, for: historyKey)
                                }
                            }
                        }
                        ForEach(store.uploaders.filter {
                            uploaderTerm.isEmpty || $0.displayName.localizedCaseInsensitiveContains(uploaderTerm)
                                || $0.username.localizedCaseInsensitiveContains(uploaderTerm)
                        }) { uploader in
                            NativeFilterOption(
                                title: uploader.displayName + (uploader.id == store.session.account?.id ? "（我）" : ""),
                                selected: filters.uploaderID == uploader.id
                            ) {
                                NativeInputHistory.shared.record(uploaderTerm, for: historyKey)
                                filters.uploaderID = uploader.id
                            }
                        }
                    } label: {
                        LabeledContent("上传人", value: store.uploaders.first { $0.id == filters.uploaderID }?.displayName ?? "全部")
                    }
                    if store.uploadersLoading { ProgressView("正在读取上传人…") }
                    if !store.uploadersError.isEmpty {
                        Text(store.uploadersError).font(.footnote).foregroundStyle(.red)
                        Button("重新读取上传人") { Task { await store.loadUploaders(refresh: true) } }
                    }
                }
                Section {
                    Toggle("指定日期范围", isOn: $filters.useDateRange)
                    if filters.useDateRange {
                        DatePicker("开始日期", selection: $filters.start, displayedComponents: .date)
                        DatePicker("结束日期", selection: $filters.end, displayedComponents: .date)
                        if NativeDay.string(filters.start) > NativeDay.string(filters.end) {
                            Text("结束日期不能早于开始日期。").font(.footnote).foregroundStyle(.red)
                        }
                    }
                } header: { Text(dateTitle) } footer: {
                    if filters.useDateRange { Text("包含开始和结束当天。日期未知的影像不参与日期范围筛选。") }
                }
            }
            .scrollContentBackground(.hidden).background(NativeTheme.background)
            .navigationTitle("筛选影像").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    Button {
                        if let clearApplied {
                            dismiss()
                            clearApplied()
                        } else {
                            filters.reset()
                        }
                    } label: { Text("清空筛选").frame(maxWidth: .infinity) }
                    .buttonStyle(NativeActionStyle())
                    .disabled(clearApplied == nil && !filters.hasFilters)
                    .accessibilityIdentifier("filter-sheet-clear")
                    Button {
                        dismiss()
                        onApply(filters)
                    } label: { Text("应用筛选").frame(maxWidth: .infinity) }
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .disabled(filters.useDateRange && NativeDay.string(filters.start) > NativeDay.string(filters.end))
                }.padding(16).background(.bar)
            }
        }
    }
    private var mediaPicker: some View {
        Picker("影像类型", selection: $filters.mediaType) {
            Text("全部").tag("")
            Text("照片").tag("photo")
            Text("实况").tag("live_photo")
            Text("视频").tag("video")
        }
        .accessibilityIdentifier("media-type-filter")
    }

}
