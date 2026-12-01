import SwiftUI

private struct NativeBatch: Decodable, Identifiable {
    let name: String
    let photo_count: Int
    let video_count: Int
    let first_archive_date: String?
    let last_archive_date: String?
    let undated_count: Int
    let last_uploaded_at: String
    let hidden: Bool
    let share_allowed: Bool
    let shareable_count: Int?
    let note: String

    var id: String { name }
    var count: Int { photo_count + video_count }
    var archiveRange: String {
        guard let first = first_archive_date, let last = last_archive_date else { return "日期未知" }
        return first == last ? first : "\(first) 至 \(last)"
    }
}

private func batchPath(_ path: String, _ parameters: [URLQueryItem]) -> String {
    var query = URLComponents()
    query.queryItems = parameters
    // Query parsing on the server treats a bare plus sign as a space.
    return path + "?" + (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
}

@MainActor private final class NativeBatchPages<Row: Decodable & Identifiable>: ObservableObject {
    private struct Page: Decodable { let items: [Row]; let total: Int }
    @Published private(set) var items: [Row] = []
    @Published private(set) var loading = false
    @Published private(set) var error = ""
    private var page = 0
    private var total = 0
    private var generation = 0
    private var requestPath = ""
    private let pageSize = 30
    var hasMore: Bool { page * pageSize < total }

    func load(session: NativeSession, path: String, parameters: [URLQueryItem], more: Bool = false, debounce: Bool = false) async {
        let key = batchPath(path, parameters)
        guard !more || (!loading && hasMore && key == requestPath) else { return }
        generation += 1
        let ticket = generation
        if requestPath != key { items = []; page = 0; total = 0; requestPath = key }
        let requestedPage = more ? page + 1 : 1
        loading = true
        error = ""
        defer { if generation == ticket { loading = false } }
        do {
            if debounce { try await Task.sleep(nanoseconds: 250_000_000) }
            let url = batchPath(path, parameters + [
                URLQueryItem(name: "page", value: String(requestedPage)),
                URLQueryItem(name: "page_size", value: String(pageSize)),
            ])
            let result: Page = try await session.get(url, refresh: true)
            guard generation == ticket, !Task.isCancelled else { return }
            if more {
                let known = Set(items.map(\.id))
                items += result.items.filter { !known.contains($0.id) }
            } else { items = result.items }
            page = requestedPage
            total = result.total
        } catch {
            if generation == ticket, !Task.isCancelled { self.error = friendly(error) }
        }
    }
}

struct NativeBatchNameField: View {
    let session: NativeSession
    @Binding var name: String
    var title = "批次名称"
    var prompt = "可留空"
    var error: String? = nil

    var body: some View {
        NativeFormField(title: title, error: error, accessory: {
            NativeHistoryMenu(key: .account(.batchName, scope: session.cacheScope), label: "批次名称历史", text: $name)
        }) {
            TextField("", text: $name, prompt: NativeTheme.inputPrompt(prompt))
                .submitLabel(.done)
                .accessibilityIdentifier("batch-name-input")
        }
        NavigationLink {
            NativeBatchPicker(session: session, name: $name)
        } label: {
            Label("选择已有批次", systemImage: "square.stack")
                .foregroundStyle(NativeTheme.accent)
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("batch-picker-link")
    }
}

private struct NativeBatchPicker: View {
    let session: NativeSession
    @Binding var name: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pages = NativeBatchPages<NativeBatch>()
    @State private var query = ""

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            Section {
                ForEach(pages.items) { batch in
                    let selected = batch.name == name.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button {
                        name = batch.name
                        UISelectionFeedbackGenerator().selectionChanged()
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(batch.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                                Text("\(batch.count) 项影像 · \(batch.archiveRange)")
                                    .font(.footnote.monospacedDigit()).foregroundStyle(NativeTheme.secondaryText)
                                if batch.hidden {
                                    Label("仅管理员可见", systemImage: "eye.slash")
                                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                                } else if !batch.share_allowed {
                                    Label("禁止链接分享", systemImage: "lock")
                                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                                }
                            }
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold)).foregroundStyle(NativeTheme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("batch-picker-option-\(batch.name)")
                }
                if pages.loading {
                    ProgressView("正在读取批次…")
                } else if !pages.error.isEmpty {
                    Text(pages.error).foregroundStyle(NativeTheme.inputError)
                    Button("重试") { Task { await load(more: !pages.items.isEmpty) } }
                } else if pages.items.isEmpty {
                    Text(term.isEmpty ? "还没有已命名的批次" : "没有找到匹配的批次")
                        .foregroundStyle(NativeTheme.secondaryText)
                } else if pages.hasMore {
                    Button("加载更多批次") { Task { await load(more: true) } }
                }
            }
            .listRowBackground(NativeTheme.surface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(NativeTheme.background)
        .navigationTitle("选择已有批次")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索批次名称")
        .scrollDismissesKeyboard(.interactively)
        .task(id: term) { await load(debounce: !term.isEmpty) }
    }

    private func load(more: Bool = false, debounce: Bool = false) async {
        await pages.load(session: session, path: "/media-batches", parameters: [
            URLQueryItem(name: "q", value: term),
        ], more: more, debounce: debounce)
    }
}

struct NativeBatchesView: View {
    private enum Visibility: String, CaseIterable {
        case all, visible, hidden

        var label: String {
            switch self {
            case .all: "全部"
            case .visible: "未隐藏"
            case .hidden: "仅管理员可见"
            }
        }
    }

    @ObservedObject var timeline: NativeTimelineStore
    @StateObject private var pages = NativeBatchPages<NativeBatch>()
    @State private var query = ""
    @State private var visibility = Visibility.all
    @State private var revision = 0

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var historyKey: NativeInputHistory.Key { .account(.batchSearch, scope: timeline.session.cacheScope) }

    var body: some View {
        List {
            if timeline.session.isAdmin {
                Picker("可见性", selection: $visibility) {
                    ForEach(Visibility.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section {
                ForEach(pages.items) { batch in
                    let searchedTerm = term
                    NavigationLink {
                        NativeBatchDetail(timeline: timeline, batch: batch, onChange: { revision += 1 })
                            .onAppear { NativeInputHistory.shared.record(searchedTerm, for: historyKey) }
                    } label: { NativeBatchSummary(batch: batch, showsName: true) }
                }
                if pages.loading { ProgressView("正在读取批次…") }
                else if !pages.error.isEmpty {
                    Text(pages.error).foregroundStyle(NativeTheme.inputError)
                    Button("重试") { Task { await load() } }
                } else if pages.items.isEmpty {
                    Text(term.isEmpty && visibility == .all ? "还没有已命名的批次" : "没有符合条件的批次")
                        .foregroundStyle(.secondary)
                } else if pages.hasMore {
                    Button("加载更多批次") { Task { await load(more: true) } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(NativeTheme.background)
        .navigationTitle("批次查询")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索批次名称")
        .searchSuggestions {
            if term.isEmpty {
                NativeRecentSearches(key: historyKey) { value in
                    query = value
                    NativeInputHistory.shared.record(value, for: historyKey)
                }
            }
        }
        .onSubmit(of: .search) { NativeInputHistory.shared.record(term, for: historyKey) }
        .task(id: "\(visibility.rawValue)|\(revision)|\(term)") { await load(debounce: !term.isEmpty) }
        .refreshable { await load() }
    }

    private func load(more: Bool = false, debounce: Bool = false) async {
        await pages.load(session: timeline.session, path: "/media-batches", parameters: [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "visibility", value: visibility.rawValue),
        ], more: more, debounce: debounce)
    }
}

private struct NativeBatchSummary: View {
    let batch: NativeBatch
    var showsName = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsName { Text(batch.name).font(.headline).foregroundStyle(.primary) }
            Text("\(batch.photo_count) 张照片 · \(batch.video_count) 个视频").font(.subheadline.monospacedDigit())
            Text("归档 · \(batch.archiveRange)").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
            if batch.first_archive_date != nil, batch.undated_count > 0 {
                Text("另有 \(batch.undated_count) 项日期未知").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
            }
            if batch.hidden {
                Label("仅管理员可见", systemImage: "eye.slash")
                    .font(.footnote.weight(.medium)).foregroundStyle(NativeTheme.accent)
            } else if !batch.share_allowed {
                Label("禁止链接分享", systemImage: "lock")
                    .font(.footnote.weight(.medium)).foregroundStyle(NativeTheme.secondaryText)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct NativeBatchDetail: View {
    @ObservedObject var timeline: NativeTimelineStore
    @State var batch: NativeBatch
    let onChange: () -> Void
    @StateObject private var pages = NativeBatchPages<NativeTimelineItem>()
    @State private var showingSettings = false
    @State private var showingShare = false
    @State private var summaryError = ""
    @State private var preview: NativeTimelineItem?

    private var session: NativeSession { timeline.session }

    var body: some View {
        List {
            Section {
                NativeBatchSummary(batch: batch, showsName: true)
                LabeledContent("最近上传", value: NativeAuditLabels.time(batch.last_uploaded_at))
                if !batch.note.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("批次备注").font(.subheadline.weight(.medium))
                        Text(batch.note).foregroundStyle(.secondary)
                    }
                }
                if session.isAdmin && summaryError.isEmpty {
                    Button("批次设置", systemImage: "slider.horizontal.3") { showingSettings = true }
                }
                if session.canEdit, let count = batch.shareable_count, summaryError.isEmpty {
                    Button { showingShare = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("分享这个批次", systemImage: "square.and.arrow.up")
                            Text(count > 0 ? "\(count) 项影像可分享" : "暂无可分享的影像")
                                .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                        }
                    }
                    .disabled(count == 0)
                }
                if !summaryError.isEmpty {
                    Text(summaryError).foregroundStyle(NativeTheme.inputError)
                    Button("重新读取") { Task { await reload() } }
                }
            }
            Section("批次影像") {
                ForEach(pages.items) { item in
                    Button { preview = item } label: { mediaRow(item) }.buttonStyle(.plain)
                }
                if pages.loading { ProgressView("正在读取影像…") }
                else if !pages.error.isEmpty {
                    Text(pages.error).foregroundStyle(NativeTheme.inputError)
                    Button("重试") { Task { await loadMedia() } }
                } else if pages.items.isEmpty {
                    Text("暂无可查看的影像").foregroundStyle(.secondary)
                } else if pages.hasMore {
                    Button("加载更多影像") { Task { await loadMedia(more: true) } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(NativeTheme.background)
        .navigationTitle("批次详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(isPresented: $showingSettings) {
            NativeBatchSettings(session: session, batch: batch, onSaved: refreshAfterChange)
                .tint(NativeTheme.accent)
        }
        .fullScreenCover(isPresented: $showingShare) {
            if let count = batch.shareable_count {
                NativeSharingView(session: session, batch: .init(name: batch.name, shareableCount: count))
                    .tint(NativeTheme.accent)
            }
        }
        .fullScreenCover(item: $preview) { item in
            NativeMediaCollection(session: session, initial: item, items: pages.items, profiles: timeline.profiles,
                                  onSaved: refreshAfterChange, onDeleted: { _ in preview = nil; refreshAfterChange() },
                                  onArchiveMoved: { _ in refreshAfterChange() })
        }
    }

    private func mediaRow(_ item: NativeTimelineItem) -> some View {
        HStack(spacing: 12) {
            Group {
                if let file = item.primary {
                    NativeMediaImage(session: session, mediaID: item.id, fileID: file.id,
                                     contentMode: .fill, showsStatus: false)
                } else {
                    Image(systemName: "photo").frame(maxWidth: .infinity, maxHeight: .infinity)
                        .foregroundStyle(.secondary).background(NativeTheme.background)
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title.flatMap { $0.isEmpty ? nil : $0 } ?? item.primary?.original_filename ?? item.label)
                    .lineLimit(2).font(.subheadline.weight(.medium))
                Text("\(item.media_type == "video" ? "视频" : item.media_type == "live_photo" ? "实况照片" : "照片") · \(item.day)")
                    .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func loadMedia(more: Bool = false) async {
        await pages.load(session: session, path: "/media", parameters: [URLQueryItem(name: "batch_name", value: batch.name)], more: more)
    }

    private func reload() async {
        async let media: Void = loadMedia()
        do {
            let url = batchPath("/media-batches/detail", [URLQueryItem(name: "name", value: batch.name)])
            let updated: NativeBatch = try await session.get(url)
            batch = updated
            summaryError = ""
        } catch {
            if !Task.isCancelled { summaryError = friendly(error) }
        }
        await media
    }

    private func refreshAfterChange() {
        onChange()
        Task { await reload() }
        Task { await timeline.reloadAfterEdit() }
    }
}

private struct NativeBatchSettings: View {
    private enum ArchiveChange: String, CaseIterable {
        case keep = "保留当前归档日期"
        case setDate = "统一为指定日期"
        case captureDate = "按拍摄日期归档"
    }

    let session: NativeSession
    let batch: NativeBatch
    let onSaved: () -> Void
    @NativeDismiss private var dismiss
    @State private var hidden: Bool
    @State private var shareAllowed: Bool
    @State private var note: String
    @State private var archive = ArchiveChange.keep
    @State private var date: Date
    @State private var saving = false
    @State private var error = ""

    init(session: NativeSession, batch: NativeBatch, onSaved: @escaping () -> Void) {
        self.session = session; self.batch = batch; self.onSaved = onSaved
        _hidden = State(initialValue: batch.hidden)
        _shareAllowed = State(initialValue: batch.share_allowed)
        _note = State(initialValue: batch.note)
        _date = State(initialValue: batch.last_archive_date.flatMap(NativeDay.date) ?? Date())
    }

    private var cleanNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var noteError: String? { cleanNote.unicodeScalars.count > 500 ? "批次备注最多 500 个字符。" : nil }
    private var hasChanges: Bool {
        hidden != batch.hidden || shareAllowed != batch.share_allowed || cleanNote != batch.note || archive != .keep
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("仅管理员可见", isOn: $hidden)
                } header: { Text(batch.name) } footer: {
                    Text("开启后，家庭成员和分享链接的访客将看不到这批影像，也适用于之后加入同名批次的影像。")
                }
                Section {
                    Toggle("允许通过链接分享", isOn: $shareAllowed)
                } header: { Text("分享") } footer: {
                    Text("关闭后，新旧分享链接都会隐藏这批影像。设为仅管理员可见时，链接中的影像也会隐藏。")
                }
                Section("归档日期") {
                    Picker("批量归档", selection: $archive) {
                        ForEach(ArchiveChange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if archive == .setDate { DatePicker("指定日期", selection: $date, displayedComponents: .date) }
                    if archive != .keep {
                        Text("应用于该批次当前的 \(batch.count) 项影像。归档日期变化后，影像会移出原日期的文件夹。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if archive == .captureDate {
                        Text("缺少拍摄日期的影像会归到「日期未知」。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    NativeFormField(title: "批次备注", error: noteError) {
                        TextField("", text: $note, prompt: NativeTheme.inputPrompt("添加批次说明"), axis: .vertical)
                            .lineLimit(3...6)
                    }
                }
                if saving { ProgressView("正在保存…") }
                if !error.isEmpty { Text(error).foregroundStyle(NativeTheme.inputError) }
            }
            .disabled(saving)
            .scrollContentBackground(.hidden).background(NativeTheme.background)
            .navigationTitle("批次设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }.disabled(saving || !hasChanges || noteError != nil)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving, hasChanges, noteError == nil else { return }
        saving = true
        error = ""
        defer { saving = false }
        var changes: [String: Any] = [:]
        if hidden != batch.hidden { changes["hidden"] = hidden }
        if shareAllowed != batch.share_allowed { changes["share_allowed"] = shareAllowed }
        if cleanNote != batch.note { changes["note"] = cleanNote }
        if archive == .setDate { changes["timeline_date"] = NativeDay.string(date) }
        if archive == .captureDate { changes["timeline_date"] = NSNull() }
        do {
            let url = batchPath("/media-batches/settings", [URLQueryItem(name: "name", value: batch.name)])
            try await session.write(url, method: "PATCH", json: changes)
            dismiss()
            onSaved()
        } catch { self.error = friendly(error) }
    }
}
