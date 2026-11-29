import SwiftUI

struct NativeTimelineFilters: View {
    @ObservedObject var store: NativeTimelineStore
    @NativeDismiss private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var uploaderID: Int?
    @State private var selected: Set<Int>
    @State private var mediaType: String
    @State private var useDateRange: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var uploaderSearch = ""
    @FocusState private var uploaderSearchFocused: Bool
    private var uploaderTerm: String { uploaderSearch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var historyKey: NativeInputHistory.Key { .account(.uploaderSearch, scope: store.session.cacheScope) }

    init(store: NativeTimelineStore) {
        self.store = store
        _uploaderID = State(initialValue: store.uploaderID)
        _selected = State(initialValue: store.selected)
        _mediaType = State(initialValue: store.mediaType)
        _useDateRange = State(initialValue: store.useDateRange)
        _start = State(initialValue: store.startDate)
        _end = State(initialValue: store.endDate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("影像") {
                    if dynamicTypeSize.isAccessibilitySize {
                        mediaPicker.pickerStyle(.menu)
                    } else {
                        mediaPicker.pickerStyle(.segmented).frame(minHeight: 44)
                    }
                    DisclosureGroup {
                        NativeFilterOption(title: "全部上传人", selected: uploaderID == nil) { uploaderID = nil }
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
                                selected: uploaderID == uploader.id
                            ) {
                                NativeInputHistory.shared.record(uploaderTerm, for: historyKey)
                                uploaderID = uploader.id
                            }
                        }
                    } label: {
                        LabeledContent("上传人", value: store.uploaders.first { $0.id == uploaderID }?.displayName ?? "全部")
                    }
                    if store.uploadersLoading { ProgressView("正在读取上传人…") }
                    if !store.uploadersError.isEmpty {
                        Text(store.uploadersError).font(.footnote).foregroundStyle(.red)
                        Button("重新读取上传人") { Task { await store.loadUploaders(refresh: true) } }
                    }
                }
                Section("人物与宠物") {
                    if store.profiles.isEmpty {
                        if store.profilesLoading { ProgressView("正在读取档案…") }
                        else if store.profilesError.isEmpty { Text("暂无档案").foregroundStyle(NativeTheme.secondaryText) }
                    } else {
                        NativeProfilePickerLink(title: "影像中的家人", session: store.session, profiles: store.profiles,
                            selection: $selected, emptyLabel: "全部家人与宠物", emptySymbol: "person.2")
                    }
                    if !store.profilesError.isEmpty {
                        Text(store.profilesError).font(.footnote).foregroundStyle(.red)
                        Button("重新读取档案") { Task { await store.loadProfiles(refresh: true) } }
                    }
                }
                Section {
                    Toggle("指定日期范围", isOn: $useDateRange)
                    if useDateRange {
                        DatePicker("开始日期", selection: $start, displayedComponents: .date)
                        DatePicker("结束日期", selection: $end, displayedComponents: .date)
                        if NativeDay.string(start) > NativeDay.string(end) {
                            Text("结束日期不能早于开始日期。").font(.footnote).foregroundStyle(.red)
                        }
                    }
                } header: { Text(store.usesUploadOrder ? "上传日期" : "归档日期") } footer: {
                    if useDateRange { Text("包含开始和结束当天。日期未知的影像不参与日期范围筛选。") }
                }
            }
            .scrollContentBackground(.hidden).background(NativeTheme.background)
            .navigationTitle("筛选影像").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button("重置") { uploaderID = nil; selected = []; mediaType = ""; useDateRange = false }
                        .buttonStyle(NativeActionStyle()).frame(minWidth: 82)
                    Button {
                        store.uploaderID = uploaderID
                        store.selected = selected
                        store.mediaType = mediaType
                        store.useDateRange = useDateRange
                        store.startDate = start
                        store.endDate = end
                        dismiss()
                    } label: { Text("应用筛选").frame(maxWidth: .infinity) }
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .disabled(useDateRange && NativeDay.string(start) > NativeDay.string(end))
                }.padding(16).background(.bar)
            }
        }
    }
    private var mediaPicker: some View {
        Picker("影像类型", selection: $mediaType) {
            Text("全部").tag("")
            Text("照片").tag("photo")
            Text("实况").tag("live_photo")
            Text("视频").tag("video")
        }
        .accessibilityIdentifier("media-type-filter")
    }

}
