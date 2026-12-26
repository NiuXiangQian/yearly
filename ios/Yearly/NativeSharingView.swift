import SwiftUI
import LinkPresentation

struct NativeShareRequest: Identifiable {
    let id = UUID()
    var day: String? = nil
    var items: [NativeTimelineItem]? = nil
}

struct NativeMediaPrivacyBadge: View {
    let restriction: NativeMediaRestriction
    var usesLightPalette = false

    var body: some View {
        Image(systemName: restriction.symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(usesLightPalette ? Color.black : Color.white)
            .frame(width: 26, height: 24)
            .background(usesLightPalette ? NativeTheme.timelineBadgeBackground : Color.black.opacity(0.75), in: Capsule())
            .allowsHitTesting(false)
            .accessibilityLabel(restriction.label)
    }
}

struct NativeSharingView: View {
    struct BatchScope {
        let name: String
        let shareableCount: Int
    }

    private enum StartMode: String, CaseIterable {
        case earliest = "从最早的回忆", year = "最近一年", halfYear = "最近半年", custom = "自定义"
    }
    private enum Route: Hashable {
        case selection, history
        case preview(PendingShare, Bool)
        case cardCopy(PendingShare)
        case link(Int, newlyCreated: Bool)
    }
    private enum PendingShare: Hashable {
        case new(NativeShareDraft, NativeShareDuration)
        case copy(Int, NativeShareDuration, String?)
    }
    private struct Bounds: Decodable { let earliest: String?; let latest: String? }

    let selectedItems: [NativeTimelineItem]?
    let batch: BatchScope?
    @StateObject private var store: NativeSharingStore
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Route] = []
    @State private var title = ""
    @State private var generateCardCopy = true
    @State private var duration = NativeShareDuration()
    @State private var profiles: [UploadProfile] = []
    @State private var profileIDs: Set<Int> = []
    @State private var allProfiles = false
    @State private var profilesLoaded = false
    @State private var profilesError = ""
    @State private var start: Date
    @State private var end: Date
    @State private var startMode: StartMode
    @State private var earliest: Date?
    @State private var latest: Date?
    @State private var dateRangeError = ""
    @State private var loadingRange = false
    @State private var creating = false
    @State private var creationError = ""

    init(session: NativeSession, day: String? = nil, selectedItems: [NativeTimelineItem]? = nil, batch: BatchScope? = nil) {
        self.selectedItems = selectedItems
        self.batch = batch
        _store = StateObject(wrappedValue: NativeSharingStore(session: session))
        if let batch, batch.name.unicodeScalars.count <= 120 { _title = State(initialValue: batch.name) }
        let day = day.flatMap(NativeDay.date)
        let date = day ?? Date()
        _start = State(initialValue: date)
        _end = State(initialValue: date)
        _startMode = State(initialValue: day == nil ? .earliest : .custom)
    }

    private var resolvedStart: Date? {
        switch startMode {
        case .earliest: earliest
        case .year: Calendar.current.date(byAdding: .month, value: -12, to: Date())
        case .halfYear: Calendar.current.date(byAdding: .month, value: -6, to: Date())
        case .custom: start
        }
    }

    private var titleError: String? {
        title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 120
            ? "分享标题最多 120 个字符。" : nil
    }

    private var selectionError: String? {
        guard let selectedItems else { return nil }
        if !(1...200).contains(selectedItems.count) { return "请选择 1 至 200 项影像。" }
        if selectedItems.contains(where: \.sharingLocked) { return "请返回时间线，取消选择禁止外链分享的影像。" }
        return nil
    }

    private var selectedProfiles: [UploadProfile] { profiles.filter { profileIDs.contains($0.id) } }

    private var profileNames: String { selectedProfiles.map(\.displayName).joined(separator: "、") }

    private var valid: Bool {
        guard duration.valid, titleError == nil, !store.busy, store.session.canEdit,
              profilesLoaded, allProfiles || !profileIDs.isEmpty else { return false }
        if let batch { return batch.shareableCount > 0 }
        if selectedItems != nil { return selectionError == nil }
        return resolvedStart.map { NativeDay.string($0) <= NativeDay.string(end) } == true
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    shareContent
                    VStack(alignment: .leading, spacing: 8) {
                        Text("链接设置").font(.headline).accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 8) {
                            NativeShareDurationField(duration: $duration, scope: store.session.cacheScope)
                            Divider()
                            NativeFormField(title: "分享标题（选填）", error: titleError, accessory: {
                                NativeHistoryMenu(key: .account(.shareTitle, scope: store.session.cacheScope), label: "分享标题历史", text: $title)
                            }) {
                                TextField("", text: $title, prompt: NativeTheme.inputPrompt("为这次分享取个名字"))
                                    .submitLabel(.done)
                            }
                            Divider()
                            NativeShareCardCopyField(enabled: $generateCardCopy)
                        }
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        Text("收到链接的人无需登录，可查看预览。")
                            .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                    }
                }
                .frame(maxWidth: 560)
                .padding(16)
                .frame(maxWidth: .infinity)
                .disabled(creating)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("创建分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(creating) }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink("分享记录", value: Route.history).disabled(creating)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if !creationError.isEmpty {
                        Label(creationError, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(NativeTheme.inputError)
                    }
                    Button {
                        let draft = NativeShareDraft(title: title, start: resolvedStart ?? start, end: end,
                            mediaIDs: selectedItems?.map(\.id), batchName: batch?.name, profileIDs: selectedProfiles.map(\.id))
                        path.append(.preview(.new(draft, duration), generateCardCopy))
                    } label: {
                        HStack {
                            if creating {
                                ProgressView().tint(NativeTheme.onAccent)
                                Text("正在创建…")
                            } else {
                                Image(systemName: generateCardCopy ? "text.bubble" : "link").accessibilityHidden(true)
                                Text("预览访客能看到的内容")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .disabled(!valid || creating)
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case let .preview(share, useAI):
                    previewView(share, useAI: useAI)
                case .selection:
                    selectionList
                case .history:
                    history
                case let .cardCopy(pendingShare):
                    NativeShareCardOptionsView(generate: { previous in
                        switch pendingShare {
                        case let .new(draft, _): return try await store.cardOptions(for: draft, previousRound: previous)
                        case let .copy(id, _, _): return try await store.cardOptions(forCopyOf: id, previousRound: previous)
                        }
                    }, create: { choice in
                        await createLink(for: pendingShare, cardCopy: choice)
                    })
                case let .link(id, newlyCreated):
                    if let share = store.shares.first(where: { $0.id == id }) {
                        NativeShareLinkView(store: store, share: share, newlyCreated: newlyCreated, onDone: { dismiss() }) { duration, useAI in
                            path.append(.preview(.copy(share.id, duration, nil), useAI))
                            return ""
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(creating)
        .task { await loadProfiles() }
        .task { if selectedItems == nil && batch == nil { await loadBounds() } }
        .onChange(of: store.created?.id) { id in
            if let id {
                let link = Route.link(id, newlyCreated: true)
                if case .cardCopy? = path.last { path.removeLast() }
                if case .preview? = path.last { path.removeLast() }
                path.append(link)
            }
        }
    }

    private var shareContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("分享内容").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                if let batch {
                    Text(batch.name).font(.title3.weight(.semibold))
                    Text("目前有 \(batch.shareableCount) 项可分享。链接也会展示后来加入批次且符合分享条件的影像。")
                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                } else if let selectedItems {
                    NavigationLink(value: Route.selection) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Text("已选 \(selectedItems.count) 项影像").font(.title3.weight(.semibold))
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            if !selectedItems.isEmpty {
                                HStack(spacing: 8) {
                                    ForEach(selectedItems.prefix(3)) { item in thumbnail(for: item) }
                                    if selectedItems.count > 3 {
                                        Text("+\(selectedItems.count - 3)").font(.footnote.weight(.semibold)).monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 52, height: 52)
                                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                                    }
                                }.accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("查看所选影像")
                    if let selectionError {
                        Label(selectionError, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(NativeTheme.inputError)
                    }
                } else {
                    dateRange
                }
                Divider()
                if profilesLoaded {
                    NativeInlineProfilePicker(title: "分享人物", session: store.session, profiles: profiles,
                        selection: Binding(get: { profileIDs }, set: { profileIDs = $0; allProfiles = false }),
                        quickLimit: 8, shortcuts: [.init(title: "全部内容", selected: allProfiles, action: {
                            allProfiles = true
                            profileIDs = []
                        })])
                    if !allProfiles && profileIDs.isEmpty {
                        Text("请选择人物或全部内容").font(.footnote).foregroundStyle(NativeTheme.inputError)
                    }
                } else if !profilesError.isEmpty {
                    Text(profilesError).font(.footnote).foregroundStyle(NativeTheme.inputError)
                    Button("重新加载人物") { Task { await loadProfiles() } }.buttonStyle(NativeActionStyle(compact: true))
                } else {
                    ProgressView("正在加载分享人物…").frame(minHeight: 44)
                }
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var dateRange: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("开始范围") {
                Picker("开始范围", selection: $startMode) {
                    ForEach(StartMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .frame(minHeight: 44)
            if startMode == .custom {
                DatePicker("开始日期", selection: $start, displayedComponents: .date).frame(minHeight: 44)
            } else if let resolvedStart {
                LabeledContent("开始日期", value: NativeDay.string(resolvedStart)).frame(minHeight: 36)
            }
            DatePicker("结束日期", selection: $end, displayedComponents: .date).frame(minHeight: 44)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { endDateShortcuts }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) { endDateShortcuts }
            }.buttonStyle(NativeActionStyle(kind: .secondary, compact: true))
            if startMode == .earliest && loadingRange { ProgressView("正在查询可分享日期…") }
            if !dateRangeError.isEmpty {
                Text(dateRangeError).font(.footnote).foregroundStyle(.secondary)
                Button("重新查询可分享日期") { Task { await loadBounds() } }.buttonStyle(NativeActionStyle(compact: true))
            }
            if let resolvedStart, NativeDay.string(resolvedStart) > NativeDay.string(end) {
                Text("结束日期不能早于开始日期。").font(.footnote).foregroundStyle(NativeTheme.inputError)
            }
            Text("范围包含起止当天。普通成员可分享自己添加的回忆。")
                .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
        }
    }

    @ViewBuilder private var endDateShortcuts: some View {
        Button("截至今天") { end = Date() }
        if let latest { Button("截至最新回忆") { end = latest } }
    }

    private var selectionList: some View {
        List {
            Section {
                ForEach(selectedItems ?? []) { item in
                    HStack(spacing: 12) {
                        thumbnail(for: item).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.primary?.original_filename ?? item.label).lineLimit(2).truncationMode(.middle)
                            Text(item.media_type == "live_photo" ? "实况照片" : item.media_type == "video" ? "视频" : "照片")
                                .font(.caption).foregroundStyle(.secondary)
                            if let restriction = item.privacyRestriction {
                                NativeMediaPrivacyBadge(restriction: restriction)
                            }
                        }
                    }
                }
            } footer: {
                Text("实况照片的静态和动态画面一起分享，计为一项。")
            }
        }
        .navigationTitle("所选影像（\(selectedItems?.count ?? 0)）")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func thumbnail(for item: NativeTimelineItem) -> some View {
        Group {
            if let file = item.primary {
                NativeMediaImage(session: store.session, mediaID: item.id, fileID: file.id, contentMode: .fill, showsStatus: false)
            } else {
                Image(systemName: "photo").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .secondarySystemBackground))
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var history: some View {
        List {
            Section {
                if !store.historyError.isEmpty {
                    Label(store.historyError, systemImage: "exclamationmark.circle").foregroundStyle(NativeTheme.inputError)
                    Button("重新加载记录") { Task { await store.load() } }.disabled(store.busy)
                }
                if store.shares.isEmpty && store.historyError.isEmpty {
                    if store.historyLoaded { Text("还没有分享记录").foregroundStyle(.secondary) }
                    else { ProgressView("正在加载分享记录…") }
                }
                ForEach(store.shares) { share in
                    NavigationLink(value: Route.link(share.id, newlyCreated: false)) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(share.displayTitle).font(.headline).lineLimit(2)
                            Text(share.scopeDescription).font(.subheadline).foregroundStyle(.secondary)
                            TimelineView(.periodic(from: .now, by: 15)) { _ in
                                HStack(spacing: 12) {
                                    Text(share.status).fontWeight(.medium).foregroundStyle(share.usable ? .primary : .secondary)
                                    Text(share.visitDescription).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .font(.footnote)
                            }
                        }
                        .padding(.vertical, 5)
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                if !store.shares.isEmpty { Text("最近 100 条") }
            }
        }
        .navigationTitle("分享记录")
        .navigationBarTitleDisplayMode(.inline)
        .task { if !store.historyLoaded { await store.load() } }
        .refreshable { await store.load() }
    }

    @ViewBuilder private func previewView(_ share: PendingShare, useAI: Bool) -> some View {
        switch share {
        case let .new(draft, duration):
            NativeGuestPreview(session: store.session, endpoint: "/shares/preview", bodyData: { try draft.payload() },
                               hours: duration.hours, useAI: useAI) { revision in
                var confirmed = draft
                confirmed.previewRevision = revision
                return await proceed(with: .new(confirmed, duration), useAI: useAI)
            }
        case let .copy(id, duration, _):
            NativeGuestPreview(session: store.session, endpoint: "/shares/\(id)/copy/preview", bodyData: { [:] },
                               hours: duration.hours, useAI: useAI) { revision in
                await proceed(with: .copy(id, duration, revision), useAI: useAI)
            }
        }
    }

    private func proceed(with share: PendingShare, useAI: Bool) async -> String {
        if useAI {
            path.append(.cardCopy(share))
            return ""
        }
        return await createLink(for: share, cardCopy: nil)
    }

    private func createLink(for share: PendingShare, cardCopy: NativeShareCardChoice?) async -> String {
        let scope = store.session.cacheScope
        let previousID = store.created?.id
        creating = true
        defer { creating = false }
        let submittedDuration: NativeShareDuration
        switch share {
        case let .new(draft, duration):
            submittedDuration = duration
            await store.create(draft, hours: duration.hours, cardCopy: cardCopy)
            if let created = store.created, created.id != previousID {
                NativeInputHistory.shared.record(draft.title, for: .account(.shareTitle, scope: scope))
            }
        case let .copy(id, duration, revision):
            submittedDuration = duration
            await store.createCopy(of: id, hours: duration.hours, previewRevision: revision, cardCopy: cardCopy)
        }
        if let created = store.created, created.id != previousID {
            submittedDuration.rememberCustomHours(scope: scope)
        }
        return store.error
    }

    private func loadProfiles() async {
        profilesError = ""
        do {
            profiles = try await store.session.get("/children")
            profileIDs = batch == nil ? Set(profiles.filter(\.isChild).map(\.id)) : []
            allProfiles = profileIDs.isEmpty
            profilesLoaded = true
        } catch {
            profilesError = friendly(error)
        }
    }

    private func loadBounds() async {
        loadingRange = true
        dateRangeError = ""
        defer { loadingRange = false }
        do {
            let bounds: Bounds = try await store.session.get("/shares/bounds")
            earliest = bounds.earliest.flatMap(NativeDay.date)
            latest = bounds.latest.flatMap(NativeDay.date)
            if earliest == nil { dateRangeError = "暂无带日期的可分享回忆，可手动指定日期。" }
        } catch { dateRangeError = friendly(error) }
    }
}

private struct NativeShareCardCopyField: View {
    static let disclosure = "将分享内容的标题、已有画面描述和关联人物的称呼发送给 OpenAI。"
    @Binding var enabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("用 AI 生成卡片文案", isOn: $enabled)
                .font(.subheadline.weight(.medium))
                .tint(NativeTheme.accent)
                .frame(minHeight: 44)
            Text("\(Self.disclosure)每轮生成 3 条，手填标题会保留。")
                .font(.footnote)
                .foregroundStyle(NativeTheme.secondaryText)
        }
    }
}

private struct NativeShareCardOptionsView: View {
    let generate: (String?) async throws -> NativeShareCardRound
    let create: (NativeShareCardChoice?) async -> String
    @State private var round: NativeShareCardRound?
    @State private var selection: Int?
    @State private var revision = 0
    @State private var loading = true
    @State private var saving = false
    @State private var error = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let round {
                    VStack(spacing: 0) {
                        ForEach(round.options.indices, id: \.self) { index in
                            if index != round.options.startIndex { Divider().padding(.horizontal, 16) }
                            optionRow(round.options[index], index: index)
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    .disabled(saving)
                }
                if loading {
                    ProgressView(round == nil ? "正在生成文案…" : "正在生成新文案…")
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("share-card-loading")
                } else {
                    Button {
                        loading = true
                        revision += 1
                    } label: {
                        Label("重新生成", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(NativeActionStyle(kind: .secondary, compact: true))
                    .accessibilityIdentifier("share-card-regenerate")
                    .disabled(saving)
                }
                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(NativeTheme.inputError)
                        .accessibilityIdentifier("share-card-error")
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("选择卡片文案")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                let choice: NativeShareCardChoice?
                if let selection, let round {
                    choice = .init(roundToken: round.round_token, index: selection)
                } else {
                    choice = nil
                }
                Task { await save(choice) }
            } label: {
                HStack {
                    if saving {
                        ProgressView().tint(NativeTheme.onAccent)
                        Text("正在创建…")
                    } else {
                        Text(selection == nil ? "用默认文案创建" : "选用并创建链接")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(NativeActionStyle(kind: .primary))
            .disabled(saving)
            .accessibilityIdentifier("share-card-apply")
            .frame(maxWidth: 560)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .task(id: revision) { await refresh() }
        .onChange(of: error) { value in
            if !value.isEmpty { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private func optionRow(_ option: NativeShareCardRound.Option, index: Int) -> some View {
        let selected = selection == index
        return Button {
            selection = selected ? nil : index
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(option.title).font(.headline).foregroundStyle(.primary)
                    Text(option.description).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.body).foregroundStyle(selected ? NativeTheme.accent : NativeTheme.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("share-card-option-\(index)")
    }

    private func refresh() async {
        error = ""
        defer { loading = false }
        do {
            let result = try await generate(round?.round_token)
            try Task.checkCancellation()
            round = result
            selection = nil
        } catch {
            if !Task.isCancelled { self.error = friendly(error) }
        }
    }

    private func save(_ choice: NativeShareCardChoice?) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        error = await create(choice)
    }
}

private struct NativeShareDuration: Hashable {
    enum Preset: Int, CaseIterable {
        case hour = 1, day = 24, threeDays = 72, week = 168, custom = 0

        var label: String {
            switch self {
            case .hour: "1 小时"
            case .day: "1 天"
            case .threeDays: "3 天"
            case .week: "7 天"
            case .custom: "自定义"
            }
        }
    }

    var preset = Preset.day
    var customHours = "24"
    var hours: Int { preset == .custom ? (Int(customHours) ?? 0) : preset.rawValue }
    var valid: Bool { (1...168).contains(hours) }

    @MainActor func rememberCustomHours(scope: String?) {
        guard preset == .custom else { return }
        NativeInputHistory.shared.record(String(hours), for: .account(.shareHours, scope: scope))
    }
}

private struct NativeShareDurationField: View {
    @Binding var duration: NativeShareDuration
    let scope: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("链接有效期") {
                Picker("链接有效期", selection: $duration.preset) {
                    ForEach(NativeShareDuration.Preset.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .frame(minHeight: 44)
            if duration.preset == .custom {
                NativeFormField(title: "有效期（小时）", error: duration.valid ? nil : "请输入 1 至 168 的整数小时。", accessory: {
                    NativeHistoryMenu(key: .account(.shareHours, scope: scope), label: "有效期历史", text: $duration.customHours)
                }) {
                    TextField("", text: $duration.customHours, prompt: NativeTheme.inputPrompt("1 至 168"))
                        .keyboardType(.numberPad)
                }
            }
        }
    }
}

private extension NativeShare {
    var status: String { revoked ? "已撤销" : usable ? "生效中" : "已到期" }
    var scopeDescription: String {
        if scope == "batch" { return batch_name.map { "批次 · \($0)" } ?? "批次分享" }
        if scope == "selection" { return "指定影像（\(selected_count ?? 0) 项）" }
        return "\(start_date) 至 \(end_date)"
    }
    var visitDescription: String { "访问 \(visit_count ?? 0) 次，访客 \(visitor_count ?? 0) 人" }
}

private struct NativeShareLinkView: View {
    @ObservedObject var store: NativeSharingStore
    let share: NativeShare
    let newlyCreated: Bool
    let onDone: () -> Void
    let onCopy: (NativeShareDuration, Bool) async -> String
    @State private var recoveredURL: URL?
    @State private var linkError = ""
    @State private var actionError = ""
    @State private var copied = false
    @State private var preparingShare = false
    @State private var systemShare: NativeShareActivityItem?
    @State private var revoking = false
    @State private var copying = false
    @State private var duration = NativeShareDuration()
    @State private var generateCardCopy = true

    private var url: URL? {
        guard share.usable else { return nil }
        return share.link(site: store.session.site) ?? recoveredURL
    }

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        if newlyCreated {
                            Label {
                                Text("链接已创建")
                            } icon: {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(NativeTheme.accent)
                            }
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        }
                        Text(share.displayTitle).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(share.card_description).font(.subheadline)
                        Text(share.scopeDescription).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        if !newlyCreated || !share.usable {
                            Text(share.status).font(.subheadline.weight(.medium))
                        }
                        if let expiration = share.expiration {
                            Label("\(expiration.formatted(date: .abbreviated, time: .shortened)) 到期", systemImage: "clock")
                                .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let url {
                        linkActions(url)
                    } else if share.usable && share.link_available == true {
                        if linkError.isEmpty {
                            ProgressView("正在读取链接…")
                        } else {
                            Label(linkError, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(NativeTheme.inputError)
                            Button("重新读取链接") { Task { await loadLink() } }.buttonStyle(NativeActionStyle(compact: true))
                                .disabled(store.busy)
                        }
                    } else if share.usable {
                        Text("此记录没有可用的分享链接。").font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !newlyCreated {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(share.visitDescription).font(.subheadline.weight(.medium)).monospacedDigit()
                            Text("访客按客户端去重").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if !actionError.isEmpty {
                        Label(actionError, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(NativeTheme.inputError)
                    }
                    if share.can_copy == true && (share.link_available != true || !share.usable) {
                        NativeShareDurationField(duration: $duration, scope: store.session.cacheScope)
                        NativeShareCardCopyField(enabled: $generateCardCopy)
                            .disabled(store.busy)
                        Button {
                            copying = true
                        } label: {
                            HStack {
                                if store.busy { ProgressView().tint(NativeTheme.onAccent) }
                                else { Image(systemName: "link.badge.plus").accessibilityHidden(true) }
                                Text(store.busy ? "正在创建…" : "按原范围创建新链接")
                            }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(NativeActionStyle(kind: .primary))
                        .disabled(store.busy || !duration.valid)
                    }
                    if !newlyCreated && share.usable {
                        Button("撤销链接", role: .destructive) { revoking = true }
                            .buttonStyle(NativeActionStyle(kind: .destructive, compact: true))
                            .disabled(store.busy)
                    }
                }
                .padding(18)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: 560)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(newlyCreated ? "分享链接" : "分享详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if newlyCreated { ToolbarItem(placement: .confirmationAction) { Button("完成", action: onDone) } }
        }
        .task { if url == nil && share.usable && share.link_available == true { await loadLink() } }
        .confirmationDialog("撤销后，收到链接的人将无法再打开", isPresented: $revoking, titleVisibility: .visible) {
            Button("撤销分享", role: .destructive) {
                Task {
                    actionError = ""
                    await store.revoke(share)
                    actionError = store.error
                }
            }
        }
        .alert("预览原分享范围？", isPresented: $copying) {
            Button("继续预览") {
                Task {
                    actionError = await onCopy(duration, generateCardCopy)
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            let notice = generateCardCopy ? "\n" + NativeShareCardCopyField.disclosure : ""
            Text("新链接有效期为 \(duration.hours) 小时。\(notice)")
        }
        .sheet(item: $systemShare) { item in
            NativeShareActivityView(item: item)
        }
    }

    private func linkActions(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(url.absoluteString)
                .font(.footnote.monospaced())
                .lineLimit(1).truncationMode(.middle)
                .accessibilityLabel(url.absoluteString)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            Button {
                UIPasteboard.general.setItems([[
                    "public.url": url,
                    "public.utf8-plain-text": url.absoluteString
                ]], options: [.localOnly: true, .expirationDate: share.expiration ?? Date()])
                copied = true
                UIAccessibility.post(notification: .announcement, argument: "链接已复制")
            } label: {
                Label(copied ? "链接已复制" : "复制链接", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(NativeActionStyle(kind: .primary))
            .disabled(store.busy)
            HStack(spacing: 8) {
                Button {
                    Task { await prepareSystemShare(url) }
                } label: {
                    HStack {
                        if preparingShare { ProgressView() }
                        else { Image(systemName: "square.and.arrow.up").accessibilityHidden(true) }
                        Text(preparingShare ? "准备发送…" : "发送链接")
                    }.frame(maxWidth: .infinity)
                }
                .disabled(preparingShare || store.busy)
                Link(destination: url) {
                    Label("打开网页", systemImage: "safari").frame(maxWidth: .infinity)
                }
                .disabled(store.busy)
            }.buttonStyle(NativeActionStyle(compact: true))
        }
    }

    private func loadLink() async {
        linkError = ""
        do {
            recoveredURL = try await store.link(for: share)
            if recoveredURL == nil { linkError = "暂时无法读取链接，请重试。" }
        } catch {
            linkError = friendly(error)
        }
    }

    private func prepareSystemShare(_ url: URL) async {
        preparingShare = true
        defer { preparingShare = false }
        var avatar: UIImage?
        if share.has_avatar == true,
           let resource: NativeMediaResource = try? await store.session.get("/public/shares/\(url.lastPathComponent)/avatar?redirect=false"),
           let raw = resource.url, let imageURL = AppConfiguration.httpsURL(raw) {
            avatar = try? await NativeMediaNetwork.image(imageURL, maximumDimension: 256)
        }
        systemShare = NativeShareActivityItem(url: url, title: share.displayTitle, image: avatar)
    }
}

private final class NativeShareActivityItem: NSObject, Identifiable, UIActivityItemSource {
    let url: URL
    let title: String
    let image: UIImage?
    var id: URL { url }

    init(url: URL, title: String, image: UIImage? = nil) {
        self.url = url
        self.title = title
        self.image = image
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        url as NSURL
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        url as NSURL
    }

    func activityViewController(_ activityViewController: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        title
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.originalURL = url
        metadata.url = url
        metadata.title = title
        if let logo = image ?? UIImage(named: "ShareLogo") {
            metadata.iconProvider = NSItemProvider(object: logo)
            metadata.imageProvider = metadata.iconProvider
        }
        return metadata
    }
}

private struct NativeShareActivityView: UIViewControllerRepresentable {
    let item: NativeShareActivityItem

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct NativeGuestPreview: View {
    private struct Entry: Decodable {
        struct ChildAge: Decodable { let name, age: String }
        let id: Int
        let kind, title: String
        let day, content, media_type: String?
        let thumbnail_file_id: Int?
        let child_ages: [ChildAge]?
        var key: String { "\(kind)-\(id)" }
    }
    private struct Preview: Decodable {
        let media_count, event_count: Int
        let dynamic: Bool
        let revision: String
        let next_offset: Int?
        let items: [Entry]
    }
    let session: NativeSession
    let endpoint: String
    let bodyData: () throws -> [String: Any]
    let hours: Int
    let useAI: Bool
    let proceed: (String) async -> String
    @State private var page: Preview?
    @State private var rows: [Entry] = []
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        List {
            if let page {
                Section {
                    Text("\(page.media_count) 项影像 · \(page.event_count) 篇日记").font(.headline)
                    Text(page.dynamic ? "范围随内容变化。有效期内新加入且符合条件的内容也会展示。" : "仅限所选影像。撤销分享权限后，相关影像将不再展示。")
                    Text("链接有效期 \(hours) 小时，持链接者无需登录。此时尚未生成链接。")
                    if useAI { Text(NativeShareCardCopyField.disclosure) }
                }.font(.subheadline)
                ForEach(rows, id: \.key) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        if let file = row.thumbnail_file_id {
                            NativeMediaImage(session: session, mediaID: row.id, fileID: file)
                                .frame(maxWidth: .infinity).frame(height: 210).clipped()
                        }
                        if let day = row.day { Text(day).font(.caption).foregroundStyle(.secondary) }
                        if !row.title.isEmpty { Text(row.title).font(.headline) }
                        if let body = row.content { Text(body) }
                        if let ages = row.child_ages {
                            Text(ages.map { $0.name + " · " + $0.age }.joined(separator: "\n")).font(.caption)
                        }
                    }.padding(.vertical, 4)
                }
                if page.next_offset != nil { Button("查看更多") { Task { await load(more: true) } }.disabled(busy) }
            }
            if busy { ProgressView() }
        }
        .navigationTitle("访客预览").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack {
                if !error.isEmpty {
                    Text(error).font(.footnote).foregroundStyle(.red)
                    Button("重新预览") { Task { await load() } }
                } else if let page {
                    Button(useAI ? "确认范围，生成卡片文案" : "确认范围，创建链接") {
                        Task {
                            busy = true
                            error = await proceed(page.revision)
                            busy = false
                        }
                    }.buttonStyle(NativeActionStyle(kind: .primary)).disabled(busy || rows.isEmpty)
                }
            }.padding().frame(maxWidth: .infinity).background(.bar)
        }
        .task { if page == nil { await load() } }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true; error = ""
        defer { busy = false }
        if !more { rows = []; page = nil }
        do {
            let path = endpoint + "?offset=\(page?.next_offset ?? 0)"
            let result: Preview = try await session.post(path, json: bodyData(), invalidatesLists: false)
            if let page, page.revision != result.revision {
                error = "内容已有变化，请重新预览。"
                return
            }
            page = result
            rows += result.items
            if rows.isEmpty { error = "没有允许展示的内容，请返回调整分享范围。" }
        } catch { if !Task.isCancelled { self.error = friendly(error) } }
    }
}
