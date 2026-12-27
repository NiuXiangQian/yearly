import SwiftUI

private func nativeRequiredNameError(_ name: String, label: String) -> String? {
    if name.unicodeScalars.count > 255 { return "\(label)最多 255 个字符。" }
    if !name.isEmpty && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return "请填写\(label)。"
    }
    return nil
}

struct NativeDiaryRequest: Identifiable {
    let id = UUID()
    var day: String?
    var items: [NativeTimelineItem] = []
}

struct NativeDiaryPreview: View {
    private enum Panel: String, Identifiable {
        case editor, share, history
        var id: Self { self }
    }

    private struct Response: Decodable {
        let entry: NativeTimelineItem
        let media: [NativeTimelineItem]

        init(from decoder: Decoder) throws {
            entry = try NativeTimelineItem(from: decoder)
            media = try decoder.container(keyedBy: CodingKeys.self).decode([NativeTimelineItem].self, forKey: .media)
        }

        private enum CodingKeys: String, CodingKey { case media }
    }

    @ObservedObject var session: NativeSession
    let initial: NativeTimelineItem
    let profiles: [UploadProfile]
    var shareScope = NativeTimelineShareScope()
    let onChanged: () -> Void
    var restoreFromTrash: (() async throws -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var detail: NativeTimelineItem?
    @State private var media: [NativeTimelineItem]?
    @State private var panel: Panel?
    @State private var refreshAfterEdit = false
    @State private var selectedMedia: NativeTimelineItem?
    @State private var loading = false
    @State private var loadRevision = 0
    @State private var restoring = false
    @State private var error = ""

    private var item: NativeTimelineItem { detail ?? initial }
    private var inTrash: Bool { restoreFromTrash != nil }
    private var editable: Bool { item.editable(by: session.account) }
    private var hasMedia: Bool { item.media_ids?.isEmpty == false }
    private var cover: NativeTimelineItem? { media?.first { $0.id == item.cover_media_id && $0.primary != nil } }

    private static let dayFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.timeZone = NativeLocalDateTime.zone
        format.dateFormat = "yyyy年M月d日 EEEE"
        return format
    }()

    private static let timeFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.timeZone = NativeLocalDateTime.zone
        format.dateFormat = "HH:mm"
        return format
    }()

    private var dateCaption: String {
        let start = NativeLocalDateTime.date(item.start_at)
        let end = NativeLocalDateTime.date(item.end_at)
        guard let start else {
            if let end { return "结束于 " + Self.dayFormat.string(from: end) + " " + Self.timeFormat.string(from: end) }
            return item.day == "日期未知" ? "日期未填写" : item.day
        }
        let day = Self.dayFormat.string(from: start)
        let time = Self.timeFormat.string(from: start)
        if let end {
            let endDay = Self.dayFormat.string(from: end)
            let endTime = Self.timeFormat.string(from: end)
            return day == endDay ? "\(day)  \(time)–\(endTime)" : "\(day) \(time) 至 \(endDay) \(endTime)"
        }
        // A diary created from a date uses midnight even when no specific time was selected.
        return time == "00:00" ? day : "\(day)  \(time)"
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider().accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    article
                    if !error.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(error).foregroundStyle(NativeTheme.inputError)
                            if !inTrash {
                                Button("重新加载") { Task { await load(refresh: true) } }
                                    .buttonStyle(NativeActionStyle(compact: true))
                                    .disabled(loading)
                            }
                        }
                        .font(.subheadline)
                    }
                    if !inTrash && hasMedia { mediaSection }
                }
                .padding(.horizontal, 24)
                .padding(.top, 36)
                .padding(.bottom, 48)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background { NativeTheme.surface.ignoresSafeArea() }
        .interactiveDismissDisabled(restoring)
        .task { if !inTrash && hasMedia { await load() } }
        .sheet(item: $panel, onDismiss: refreshEditedDiary) { destination in
            switch destination {
            case .editor:
                NativeDiaryEditor(session: session, profiles: profiles, existing: item) {
                    refreshAfterEdit = true
                }
            case .share:
                NativeSharingView(session: session, day: item.day, input: shareScope)
            case .history:
                NavigationStack {
                    NativeAuditView(session: session, resourceType: "timeline_event", resourceID: String(item.id))
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = nil } } }
                }
            }
        }
        .fullScreenCover(item: $selectedMedia) { selected in
            NativeMediaCollection(session: session, initial: selected, items: media ?? [], profiles: profiles,
                                  onSaved: onChanged, onDeleted: { deleted in
                selectedMedia = nil
                media?.removeAll { $0.id == deleted.id }
                onChanged()
                Task { await load(refresh: true) }
            })
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button("关闭") { dismiss() }
                .buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                .disabled(restoring)
            Spacer(minLength: 0)
            if let restoreFromTrash {
                if restoring {
                    ProgressView("正在恢复…").padding(.horizontal, 8)
                } else if editable {
                    Button("恢复日记") { Task { await restore(restoreFromTrash) } }
                        .buttonStyle(NativeActionStyle(kind: .primary, compact: true))
                }
            } else {
                if editable {
                    Button("编辑日记") { panel = .editor }
                        .buttonStyle(NativeActionStyle(compact: true))
                }
                Menu {
                    if editable && NativeDay.date(item.day) != nil {
                        Button("分享当天回忆", systemImage: "square.and.arrow.up") { panel = .share }
                    }
                    Button("修改记录", systemImage: "clock.arrow.circlepath") { panel = .history }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("日记操作")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .tint(NativeTheme.accent)
    }

    private var article: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Label(dateCaption, systemImage: "calendar")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NativeTheme.accent)
                Text(item.label)
                    .font(NativeTheme.display)
                    .accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                if let people = item.children, !people.isEmpty {
                    Label(people.map { $0.nickname.isEmpty ? $0.name : $0.nickname }.joined(separator: "、"),
                          systemImage: "person.2")
                        .font(.subheadline)
                        .foregroundStyle(NativeTheme.secondaryText)
                }
            }
            Rectangle().fill(NativeTheme.accent).frame(width: 36, height: 2).accessibilityHidden(true)
            if let content = item.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: content)
                    .font(.title3)
                    .lineSpacing(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("这篇日记还没有正文。").foregroundStyle(NativeTheme.secondaryText)
            }
        }
    }

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关联影像").font(.headline).accessibilityAddTraits(.isHeader)
            if let media {
                if media.isEmpty {
                    Text("关联影像暂不可查看。").font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                } else {
                    if let cover { thumbnail(cover, ratio: 16.0 / 10.0) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                        ForEach(media.filter { $0.id != cover?.id }) { linked in
                            thumbnail(linked, ratio: 1)
                        }
                    }
                }
            } else if error.isEmpty {
                ProgressView("正在读取关联影像…")
            }
        }
    }

    private func thumbnail(_ linked: NativeTimelineItem, ratio: CGFloat) -> some View {
        Button {
            selectedMedia = linked
        } label: {
            Color.clear.aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if let file = linked.primary {
                        NativeMediaImage(session: session, mediaID: linked.id, fileID: file.id)
                            .allowsHitTesting(false)
                    } else {
                        Image(systemName: linked.media_type == "video" ? "video" : "photo")
                            .foregroundStyle(NativeTheme.secondaryText)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if linked.media_type == "video" && linked.primary != nil {
                        NativeVideoBadge(duration: linked.videoDuration).padding(8)
                    }
                }
                .background(NativeTheme.background)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(linked.primary?.original_filename ?? linked.label)
        .accessibilityValue(linked.videoDuration.map { "视频时长 \($0)" } ?? "")
        .accessibilityHint("打开关联影像")
    }

    private func refreshEditedDiary() {
        guard refreshAfterEdit else { return }
        refreshAfterEdit = false
        onChanged()
        Task { await load(refresh: true, closeIfDeleted: true) }
    }

    private func load(refresh: Bool = false, closeIfDeleted: Bool = false) async {
        loadRevision += 1
        let revision = loadRevision
        loading = true
        error = ""
        defer { if revision == loadRevision { loading = false } }
        do {
            let response: Response = try await session.get("/events/\(initial.id)", refresh: refresh)
            guard !Task.isCancelled, revision == loadRevision else { return }
            var entry = response.entry
            entry.kind = "event"
            detail = entry
            media = response.media.map { current in
                var linked = current
                linked.kind = "media"
                return linked
            }
        } catch {
            guard !Task.isCancelled, revision == loadRevision else { return }
            if closeIfDeleted, (error as? NativeAPIError)?.status == 404 {
                dismiss()
            } else {
                self.error = friendly(error)
            }
        }
    }

    private func restore(_ action: () async throws -> Void) async {
        guard !restoring else { return }
        restoring = true
        error = ""
        defer { restoring = false }
        do {
            try await action()
            dismiss()
        } catch { self.error = friendly(error) }
    }
}

struct NativeDiaryEditor: View {
    @ObservedObject var session: NativeSession
    let profiles: [UploadProfile]
    var existing: NativeTimelineItem?
    var request: NativeDiaryRequest?
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var titlePrefix = ""
    @State private var content = ""
    @State private var start = NativeLocalDateTime.localNow
    @State private var end = NativeLocalDateTime.localNow
    @State private var useStart = false
    @State private var useEnd = false
    @State private var originalStart: String?
    @State private var originalEnd: String?
    @State private var people: Set<Int> = []
    @State private var linked: [NativeTimelineItem] = []
    @State private var linkedIDs: [Int] = []
    @State private var cover: Int?
    @State private var allowed: Bool? = true
    @State private var editingKey = ""
    @State private var draftWarning = ""
    @State private var permitted = false
    @State private var modifier: String?
    @State private var ready = false
    @State private var busy = false
    @State private var deleting = false
    @State private var failure = ""

    private var draftKey: String {
        let selected = (request?.items ?? []).map { String($0.id) }.sorted().joined(separator: ",")
        return "diary-draft|\(session.cacheScope ?? "")|\(request?.day ?? "")|\(selected)"
    }

    private struct Diary: Decodable {
        let title: String
        let content: String
        let start_at: String?
        let end_at: String?
        let cover_media_id: Int?
        let child_ids: [Int]
        let media_ids: [Int]
        let media: [NativeTimelineItem]
        let share_allowed: Bool
        let can_edit: Bool?
        let created_by: Int?
        let updated_by_name: String?
    }

    var body: some View {
        NavigationStack {
            Form {
                if ready {
                    Group {
                    Section("日记内容") {
                        NativeFormField(
                            title: titlePrefix.isEmpty ? "标题" : "精选名称",
                            hint: "必填，最多 \(255 - titlePrefix.unicodeScalars.count) 个字符。",
                            error: (titlePrefix + title).unicodeScalars.count > 255 ? "标题太长，请缩短后再保存。" :
                                nativeRequiredNameError(title, label: "日记标题")
                        ) {
                            TextField("", text: $title).accessibilityIdentifier("diary-title")
                        }
                        NativeFormField(
                            title: "正文",
                            error: content.unicodeScalars.count > 50_000 ? "日记内容最多 50,000 个字符。" : nil
                        ) {
                            TextField("", text: $content, prompt: NativeTheme.inputPrompt("记录这段回忆"), axis: .vertical)
                                .lineLimit(4...12)
                        }
                        if !draftWarning.isEmpty { Text(draftWarning).foregroundStyle(NativeTheme.inputError) }
                        if allowed == nil {
                            Text("草稿未记录可见范围，请在保存前选择。")
                            Button("仅管理员可见") { allowed = false }
                            Button("家人可见并可通过外链分享") { allowed = true }
                        } else {
                            Toggle("家人可见并可通过外链分享", isOn: Binding(
                                get: { allowed == true }, set: { allowed = $0 }
                            )).accessibilityIdentifier("diary-visibility")
                        }
                        if permitted && !session.isAdmin && allowed != true {
                            Text("仅管理员可见。正式保存后你也无法查看。").font(.footnote).foregroundStyle(NativeTheme.inputError)
                        } else {
                            Text("关闭后，此日记仅管理员可见，也不会出现在任何分享链接中。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if existing == nil {
                            Button("保存到本机草稿", action: saveDraft)
                                .disabled(title.isEmpty && content.isEmpty)
                            Text("再次从相同日期和影像写日记时恢复草稿。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("时间") {
                        Toggle("设置开始时间", isOn: $useStart)
                        if useStart { DatePicker("开始时间", selection: $start).environment(\.timeZone, NativeLocalDateTime.zone) }
                        Toggle("设置结束时间", isOn: $useEnd)
                        if useEnd { DatePicker("结束时间", selection: $end).environment(\.timeZone, NativeLocalDateTime.zone) }
                        if useStart && useEnd && end < start { Text("结束时间不能早于开始时间。").font(.caption).foregroundStyle(.red) }
                    }
                    Section {
                        NativeInlineProfilePicker(title: "人物与宠物", session: session, profiles: profiles, selection: $people)
                    }
                    if !linkedIDs.isEmpty {
                        Section("关联影像") {
                            Picker("日记封面", selection: $cover) {
                                Text("自动").tag(nil as Int?)
                                ForEach(linked.filter { linkedIDs.contains($0.id) }) { item in
                                    Text(item.primary?.original_filename ?? item.label).tag(Optional(item.id))
                                }
                                if let cover, !linked.contains(where: { $0.id == cover }) {
                                    Text("原封面").tag(Optional(cover))
                                }
                            }
                            ForEach(linked.filter { linkedIDs.contains($0.id) }) { item in
                                Button("移除 \(item.primary?.original_filename ?? item.label)", systemImage: "minus.circle", role: .destructive) {
                                    linkedIDs.removeAll { $0 == item.id }
                                    if cover == item.id { cover = nil }
                                }
                            }
                        }
                    }
                    if existing != nil && permitted {
                        Button("移到回收站", role: .destructive) { deleting = true }
                    }
                    }.disabled(!permitted)
                    if let existing {
                        Section("修改记录") {
                            if !permitted { Label("已锁定，只能编辑自己添加的日记", systemImage: "lock.fill") }
                            LabeledContent("修改人", value: modifier ?? "暂无记录")
                            NavigationLink("修改日志") { NativeAuditView(session: session, resourceType: "timeline_event", resourceID: String(existing.id)) }
                        }
                    }
                } else if !busy { Button("重新加载日记") { Task { await load() } } }
                if busy { ProgressView("正在处理…") }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .disabled(busy)
            .scrollContentBackground(.hidden)
            .background(NativeTheme.background)
            .navigationTitle(existing == nil ? "写日记" : "编辑日记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .buttonStyle(NativeActionStyle(kind: .primary, compact: true))
                        .disabled(!permitted || !ready || busy || allowed == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  (titlePrefix + title).unicodeScalars.count > 255 || content.unicodeScalars.count > 50_000 || (useStart && useEnd && end < start))
                }
            }
            .interactiveDismissDisabled(busy)
            .task { await load() }
            .onChange(of: session.cacheScope) { _ in dismiss() }
            .confirmationDialog("将日记移到回收站？", isPresented: $deleting, titleVisibility: .visible) {
                Button("移到回收站", role: .destructive) { Task { await save(remove: true) } }
            } message: { Text("关联的影像仍保存在时间线中。") }
        }
    }

    private func saveDraft() {
        guard existing == nil, permitted, !busy, editingKey == draftKey else { return }
        var draft: [String: Any] = [
            "title": title, "content": content, "use_start": useStart, "use_end": useEnd,
            "start": start, "end": end, "child_ids": people.sorted(), "media_ids": linkedIDs,
        ]
        draft["share_allowed"] = allowed
        draft["cover_media_id"] = cover
        UserDefaults.standard.set(draft, forKey: editingKey)
        dismiss()
    }

    private func restoreDraft(_ draft: [String: Any]) async throws {
        title = draft["title"] as? String ?? ""
        content = draft["content"] as? String ?? ""
        allowed = draft["share_allowed"] as? Bool
        if let value = draft["start"] as? Date { start = value }
        if let value = draft["end"] as? Date { end = value }
        useStart = draft["use_start"] as? Bool ?? useStart
        useEnd = draft["use_end"] as? Bool ?? useEnd
        let savedPeople = Set(draft["child_ids"] as? [Int] ?? Array(people))
        people = savedPeople.intersection(profiles.map(\.id))
        let ids = draft["media_ids"] as? [Int] ?? linkedIDs
        var available: [NativeTimelineItem] = []
        for offset in stride(from: 0, to: ids.count, by: 200) {
            let chunk = Array(ids.dropFirst(offset).prefix(200))
            let page: NativeSelectedMedia = try await session.personal("/family/selection", json: ["ids": chunk])
            try Task.checkCancellation()
            available.append(contentsOf: page.items)
        }
        linked = available
        linkedIDs = available.map(\.id)
        let savedCover = draft["media_ids"] == nil ? cover : draft["cover_media_id"] as? Int
        cover = savedCover.flatMap { linkedIDs.contains($0) ? $0 : nil }
        if linkedIDs.count < ids.count || people != savedPeople {
            draftWarning = "部分影像或档案已不可用，已从本次编辑中移除。保存前请核对。"
        }
    }

    private func load() async {
        guard !ready, !busy else { return }
        editingKey = draftKey
        busy = true; failure = ""
        defer { busy = false }
        do {
            if let existing {
                let diary: Diary = try await session.get("/events/\(existing.id)")
                permitted = session.account?.canEdit(ownerID: diary.created_by, allowed: diary.can_edit) ?? false
                modifier = diary.updated_by_name
                titlePrefix = diary.title.hasPrefix(NativeHighlight.prefix) ? NativeHighlight.prefix : ""
                title = String(diary.title.dropFirst(titlePrefix.count))
                content = diary.content; people = Set(diary.child_ids)
                linked = diary.media; linkedIDs = diary.media_ids; cover = diary.cover_media_id; allowed = diary.share_allowed
                originalStart = diary.start_at; originalEnd = diary.end_at
                if let value = NativeLocalDateTime.date(diary.start_at) { start = value; useStart = true }
                if let value = NativeLocalDateTime.date(diary.end_at) { end = value; useEnd = true }
            } else {
                permitted = session.canEdit
                linked = request?.items ?? []
                linkedIDs = linked.map(\.id)
                people = Set(linked.flatMap { $0.child_ids ?? $0.children?.map(\.id) ?? [] })
                    .intersection(profiles.map(\.id))
                cover = linkedIDs.first
                if let day = request?.day, let date = NativeLocalDateTime.date(day + "T00:00:00") {
                    start = date; end = date; useStart = true
                }
                if permitted, let draft = UserDefaults.standard.dictionary(forKey: editingKey) {
                    try await restoreDraft(draft)
                }
            }
            guard !Task.isCancelled, editingKey == draftKey else { return }
            ready = true
        } catch { failure = friendly(error) }
    }

    private func save(remove: Bool = false) async {
        guard permitted, !busy, let allowed, editingKey == draftKey else { return }
        busy = true; failure = ""
        defer { busy = false }
        do {
            if remove, let existing {
                try await session.write("/events/\(existing.id)", method: "DELETE", json: [:])
            } else {
                let startValue = start == NativeLocalDateTime.date(originalStart) ? originalStart : NativeLocalDateTime.string(start)
                let endValue = end == NativeLocalDateTime.date(originalEnd) ? originalEnd : NativeLocalDateTime.string(end)
                let payload: [String: Any] = [
                    "title": titlePrefix + title, "content": content, "share_allowed": allowed, "child_ids": people.sorted(),
                    "media_ids": linkedIDs, "cover_media_id": cover as Any? ?? NSNull(),
                    "start_at": (useStart ? startValue : nil) as Any? ?? NSNull(),
                    "end_at": (useEnd ? endValue : nil) as Any? ?? NSNull(),
                ]
                try await session.write(existing.map { "/events/\($0.id)" } ?? "/events", method: existing == nil ? "POST" : "PUT", json: payload)
            }
            if existing == nil { UserDefaults.standard.removeObject(forKey: editingKey) }
            onSaved()
            dismiss()
        } catch { failure = friendly(error) }
    }
}

struct NativeFolder: Decodable, Identifiable {
    let id: Int
    let name: String
    let media_count: Int
    let share_allowed: Bool
    let can_edit: Bool?
    let owner_id: Int?
    let owner_name: String?
    let updated_by_name: String?
    func editable(by account: UploadAccount?) -> Bool { account?.canEdit(ownerID: owner_id, allowed: can_edit) ?? false }
}

struct NativeDaySettings: View {
    @ObservedObject var store: NativeTimelineStore
    let day: String
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [NativeFolder] = []
    @State private var busy = false
    @State private var status = ""
    @State private var failure = ""
    @State private var reset = false
    @State private var editingFolder: NativeFolder?
    @State private var creatingFolder = false
    private var dated: Bool { NativeDay.date(day) != nil }

    var body: some View {
        NavigationStack {
            Form {
                if dated {
                    Section {
                        Toggle("当天内容对家人可见并可通过外链分享", isOn: Binding(get: { store.daySharing[day] ?? true }, set: { allowed in
                            Task { await perform("当天可见范围已保存") { try await store.setDaySharing(day, allowed: allowed) } }
                        })).disabled(!store.session.isAdmin)
                        NavigationLink("当天设置修改日志") { NativeAuditView(session: store.session, resourceType: "timeline_day", resourceID: day) }
                    } footer: { Text("管理员可设置当天的分享权限。关闭后，这一天的内容会从现有及新建分享中隐藏。") }
                    Section("当天文件夹") {
                        ForEach(folders) { folder in
                            Button { editingFolder = folder } label: {
                                LabeledContent(folder.name, value: "\(folder.media_count) 项" + (folder.editable(by: store.session.account) ? "" : " · 已锁定"))
                            }
                        }
                        Button("新建文件夹", systemImage: "folder.badge.plus") { creatingFolder = true }
                    }
                }
                Section("排序") {
                    Button("恢复当天默认排序", systemImage: "arrow.counterclockwise") { reset = true }
                        .disabled(store.items.contains { $0.day == day && !$0.editable(by: store.session.account) })
                }
                if busy { ProgressView("正在处理…") }
                if !failure.isEmpty {
                    Text(failure).foregroundStyle(.red)
                    if dated { Button("重新读取文件夹") { Task { await reloadFolders() } } }
                }
                if !status.isEmpty { Label(status, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            }
            .disabled(busy)
            .navigationTitle(dated ? day + " 设置" : "日期未知 · 设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { if dated { await reloadFolders() } }
            .confirmationDialog("恢复当天默认排序？", isPresented: $reset, titleVisibility: .visible) {
                Button("恢复排序", role: .destructive) {
                    Task {
                        await perform("已恢复默认排序") {
                            try await store.session.write("/media/reset-order", method: "POST", json: ["day": dated ? day as Any : NSNull()])
                            await store.load()
                        }
                    }
                }
            } message: { Text("当天的影像及文件夹会恢复默认排序。") }
            .sheet(item: $editingFolder) { folder in
                NativeFolderEditor(session: store.session, day: day, folder: folder, onSaved: folderChanged)
            }
            .sheet(isPresented: $creatingFolder) {
                NativeFolderEditor(session: store.session, day: day, folder: nil, onSaved: folderChanged)
            }
        }
    }

    private func folderChanged() {
        Task { await reloadFolders(); await store.load() }
    }

    private func reloadFolders() async {
        await perform("") { folders = try await store.session.get("/folders?day=\(day)") }
    }

    private func perform(_ confirmation: String, operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; failure = ""; status = ""
        defer { busy = false }
        do { try await operation(); status = confirmation }
        catch { failure = friendly(error) }
    }
}

private struct NativeFolderEditor: View {
    let session: NativeSession
    let day: String
    let folder: NativeFolder?
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var allowed = true
    @State private var busy = false
    @State private var failure = ""
    @State private var deleting = false

    private var editable: Bool { folder.map { $0.editable(by: session.account) } ?? session.canEdit }
    var body: some View {
        NavigationStack {
            Form {
                NativeFormField(
                    title: "文件夹名称", hint: "必填，最多 255 个字符。",
                    error: nativeRequiredNameError(name, label: "文件夹名称")
                ) {
                    TextField("", text: $name)
                }
                .disabled(!editable)
                if folder != nil {
                    Toggle("家人可见并可通过外链分享", isOn: $allowed).disabled(!editable)
                    if editable { Button("删除文件夹", role: .destructive) { deleting = true } }
                    if let folder {
                        if !editable { Label("已锁定", systemImage: "lock.fill") }
                        LabeledContent("创建人", value: folder.owner_name ?? "历史记录")
                        LabeledContent("修改人", value: folder.updated_by_name ?? "暂无记录")
                        NavigationLink("修改日志") { NativeAuditView(session: session, resourceType: "timeline_folder", resourceID: String(folder.id)) }
                    }
                }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle(folder == nil ? "新建文件夹" : "编辑文件夹")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "保存中…" : "保存") { Task { await save() } }
                        .disabled(!editable || busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.unicodeScalars.count > 255)
                }
            }
            .onAppear { name = folder?.name ?? ""; allowed = folder?.share_allowed ?? true }
            .interactiveDismissDisabled(busy)
            .confirmationDialog("删除文件夹？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除文件夹", role: .destructive) { Task { await save(remove: true) } }
            } message: { Text("文件夹内的影像会回到当天时间线。") }
        }
    }

    private func save(remove: Bool = false) async {
        guard editable, !busy else { return }
        busy = true; failure = ""
        defer { busy = false }
        do {
            if let folder {
                try await session.write("/folders/\(folder.id)", method: remove ? "DELETE" : "PUT",
                                        json: remove ? [:] : ["name": name, "share_allowed": allowed])
            } else {
                try await session.write("/folders", method: "POST", json: ["name": name, "timeline_date": day])
            }
            onSaved()
            dismiss()
        } catch { failure = friendly(error) }
    }
}

struct NativeFolderMove: View {
    let session: NativeSession
    let items: [NativeTimelineItem]
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [NativeFolder] = []
    @State private var busy = false
    @State private var failure = ""
    private var day: String? {
        guard let first = items.first?.day, NativeDay.date(first) != nil, items.allSatisfy({ $0.day == first }) else { return nil }
        return first
    }

    var body: some View {
        NavigationStack {
            List {
                if items.contains(where: { $0.folder_id != nil }) {
                    Button("移回当天时间线", systemImage: "arrow.uturn.backward") { Task { await move(to: nil) } }
                }
                ForEach(folders) { folder in
                    Button(folder.name, systemImage: "folder") { Task { await move(to: folder.id) } }
                        .disabled(!folder.editable(by: session.account) || items.allSatisfy { $0.folder_id == folder.id })
                }
                if busy { ProgressView("正在处理…") }
                else if day == nil { Text("选择同一天的影像，即可移入当天文件夹。") }
                else if folders.isEmpty && failure.isEmpty { Text("当天没有文件夹，可从当天设置新建。") }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("移动 \(items.count) 项影像")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
            .task {
                guard let day else { return }
                busy = true
                defer { busy = false }
                do { folders = try await session.get("/folders?day=\(day)") }
                catch { failure = friendly(error) }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func move(to folder: Int?) async {
        guard !busy else { return }
        busy = true; failure = ""
        defer { busy = false }
        do {
            try await session.write("/folders/move-media", method: "POST", json: [
                "media_ids": items.map(\.id), "folder_id": folder as Any? ?? NSNull(),
            ])
            onSaved()
            dismiss()
        } catch { failure = friendly(error) }
    }
}

struct NativeBatchMediaEditor: View {
    private enum Page: Hashable { case archive }

    private enum ArchiveChange: String, CaseIterable {
        case keep = "保留原日期", setDate = "指定日期", captureDate = "按拍摄日期"
    }

    private enum BatchNameChange: String, CaseIterable {
        case keep = "保留原名称", rename = "设置批次", clear = "清除名称"
    }

    private enum PeopleMode: String, CaseIterable {
        case add, remove, replace

        var label: String {
            switch self {
            case .add: "追加"
            case .remove: "移除"
            case .replace: "替换"
            }
        }

        var detail: String {
            switch self {
            case .add: "在已有的关联上追加所选人物与宠物。"
            case .remove: "解除所选人物与宠物的关联。"
            case .replace: "用所选人物与宠物替换全部关联。"
            }
        }
    }

    @ObservedObject var store: NativeTimelineStore
    let items: [NativeTimelineItem]
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var archive = ArchiveChange.keep
    @State private var batchName = BatchNameChange.keep
    @State private var date = Date()
    @State private var newName = ""
    @State private var mode = PeopleMode.add
    @State private var people: Set<Int> = []
    @State private var busy = false
    @State private var failure = ""
    @State private var moving = false
    @State private var moved = false
    @State private var confirmingPeople = false

    private var archiveChanged: Bool { archive != .keep || batchName != .keep }
    private var batchError: String? { nativeRequiredNameError(newName, label: "批次名称") }
    private var canSaveArchive: Bool {
        archiveChanged && (batchName != .rename || (!newName.isEmpty && batchError == nil))
    }

    private var peopleAction: String {
        mode == .replace && people.isEmpty ? "清空关联" : "\(mode.label)关联"
    }

    var body: some View {
        NavigationStack {
            List {
                VStack(alignment: .leading, spacing: 12) {
                    Text("已选 \(items.count) 项影像").font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 8) {
                        ForEach(items.prefix(3)) { item in
                            ZStack {
                                Color.primary.opacity(0.06)
                                if let file = item.primary {
                                    NativeMediaImage(session: store.session, mediaID: item.id, fileID: file.id,
                                                     contentMode: .fill, showsStatus: false)
                                } else {
                                    Image(systemName: "photo").foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 50, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        }
                        if items.count > 3 {
                            Text("+\(items.count - 3)").font(.caption.weight(.semibold)).monospacedDigit()
                                .minimumScaleFactor(0.75).lineLimit(1)
                                .foregroundStyle(NativeTheme.secondaryText)
                                .frame(width: 50, height: 50)
                                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                    .accessibilityHidden(true)
                }
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
                Section {
                    NavigationLink(value: Page.archive) {
                        NativeSettingsLabel(title: "归档与批次", symbol: "calendar", detail: "调整归档日期和批次名称")
                    }
                    Button { moving = true } label: {
                        HStack {
                            NativeSettingsLabel(title: "移动到文件夹", symbol: "folder", detail: "移入当天文件夹或移回时间线")
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                    }
                    .tint(Color.primary)
                }
                peopleSection
            }
            .onAppear { failure = "" }
            .disabled(busy)
            .listStyle(.insetGrouped)
            .navigationTitle("批量整理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .archive: archiveForm
                    }
                }
                .onAppear { failure = "" }
                .navigationBarBackButtonHidden(busy)
            }
            .task {
                if store.profiles.isEmpty && store.profilesError.isEmpty { await store.loadProfiles() }
            }
            .alert("\(peopleAction)？", isPresented: $confirmingPeople) {
                Button(peopleAction, role: .destructive) { Task { await savePeople() } }
                Button("取消", role: .cancel) { }
            } message: {
                if people.isEmpty {
                    Text("将清空所选 \(items.count) 项影像的人物与宠物关联。")
                } else if mode == .replace {
                    Text("所选 \(items.count) 项影像将改为关联这 \(people.count) 个档案。")
                } else {
                    Text("将从所选 \(items.count) 项影像移除这 \(people.count) 个档案的关联。")
                }
            }
            .sheet(isPresented: $moving, onDismiss: finishFolderMove) {
                NativeFolderMove(session: store.session, items: items) { moved = true }
            }
        }
        .interactiveDismissDisabled(busy || archiveChanged || !people.isEmpty)
    }

    private var archiveForm: some View {
        Form {
            Section {
                Picker("归档日期", selection: $archive) {
                    ForEach(ArchiveChange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("batch-archive-choice")
                if archive == .setDate {
                    DatePicker("指定日期", selection: $date, displayedComponents: .date)
                } else if archive == .captureDate {
                    Text("按各自的拍摄日期归档，缺少拍摄日期的影像归到「日期未知」。")
                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                }
                Picker("批次名称", selection: $batchName) {
                    ForEach(BatchNameChange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("batch-name-choice")
                if batchName == .rename {
                    NativeBatchNameField(session: store.session, name: $newName, title: "目标批次名称",
                        prompt: "输入批次名称", error: batchError)
                }
            } header: {
                Text("应用于所选 \(items.count) 项影像")
            } footer: {
                if archive != .keep && items.contains(where: { $0.folder_id != nil }) {
                    Text("归档日期变化后，影像会移出原日期的文件夹。")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy)
        .navigationTitle("归档与批次")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            saveBar("保存更改", enabled: canSaveArchive) { Task { await organize() } }
        }
    }

    private var peopleSection: some View {
        Section {
            Picker("关联方式", selection: $mode) {
                ForEach(PeopleMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            NativeInlineProfilePicker(title: "人物与宠物", session: store.session, profiles: store.profiles, selection: $people,
                quickLimit: 8, loading: store.profilesLoading, error: store.profilesError,
                retry: { Task { await store.loadProfiles(refresh: true) } })
            saveControls(peopleAction,
                         enabled: !store.profilesLoading && store.profilesError.isEmpty && (!people.isEmpty || mode == .replace),
                         destructive: mode == .replace && people.isEmpty) {
                if mode == .add { Task { await savePeople() } }
                else { confirmingPeople = true }
            }
        } footer: {
            Text(mode.detail)
        }
        .disabled(busy)
    }

    private func saveBar(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        saveControls(title, enabled: enabled, action: action)
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    private func saveControls(_ title: String, enabled: Bool, destructive: Bool = false,
                         action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !failure.isEmpty {
                Label(failure, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(NativeTheme.inputError)
            }
            Button(role: destructive ? .destructive : nil, action: action) {
                HStack {
                    if busy { ProgressView().tint(destructive ? .red : NativeTheme.onAccent) }
                    Text(busy ? "正在保存…" : title)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(NativeActionStyle(kind: destructive ? .destructive : .primary))
            .disabled(busy || !enabled)
        }
    }

    private func finishFolderMove() {
        guard moved else { return }
        onSaved()
        dismiss()
        Task { await store.load() }
    }

    private func organize() async {
        var changes: [String: Any] = [:]
        switch batchName {
        case .keep: break
        case .rename: changes["batch_name"] = newName
        case .clear: changes["batch_name"] = ""
        }
        switch archive {
        case .keep: break
        case .setDate: changes["timeline_date"] = NativeDay.string(date)
        case .captureDate: changes["timeline_date"] = NSNull()
        }
        await save("/media/batch-organize", changes: changes)
    }

    private func savePeople() async {
        await save("/media/batch-children", changes: ["mode": mode.rawValue, "child_ids": people.sorted()])
    }

    private func save(_ path: String, changes: [String: Any]) async {
        guard !busy, !items.isEmpty else { return }
        guard items.allSatisfy({ $0.editable(by: store.session.account) }) else {
            failure = "部分影像当前无法编辑，请返回时间线重新选择。"
            return
        }
        let scope = store.session.cacheScope
        busy = true
        failure = ""
        defer { busy = false }
        var payload = changes
        payload["media_ids"] = items.map(\.id)
        do {
            try await store.session.write(path, method: "POST", json: payload)
            if let name = changes["batch_name"] as? String {
                NativeInputHistory.shared.record(name, for: .account(.batchName, scope: scope))
            }
            onSaved()
            dismiss()
            await store.load()
        } catch {
            failure = friendly(error)
        }
    }
}
