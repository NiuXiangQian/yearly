import SwiftUI

private enum DuplicateReviewStatus: String, Decodable {
    case pending, duplicate, different, ignored

    var label: String {
        switch self {
        case .pending: return "待确认"
        case .duplicate: return "已确认重复"
        case .different: return "已标为不同"
        case .ignored: return "已忽略"
        }
    }

    var notice: String {
        switch self {
        case .pending: return "待确认"
        case .duplicate: return "已确认重复，两份影像均已保留。"
        case .different: return "已标为不同影像。"
        case .ignored: return "已忽略这组，两份影像均已保留。"
        }
    }
}

private enum DuplicateAction {
    case review(DuplicateReviewStatus)
    case keep(Int)
}

private struct DuplicateKeepResult: Decodable {
    let trashed_id: Int
}

private enum DuplicateMatchKind: String, Decodable {
    case photo, video, still
    case livePhoto = "live_photo"

    var label: String {
        switch self {
        case .photo: return "照片画面相近"
        case .video: return "视频内容相近"
        case .still: return "静帧相近，实况内容有差异"
        case .livePhoto: return "实况照片内容相近"
        }
    }
}

private struct DuplicateCopy: Identifiable, Decodable {
    let media: NativeTimelineItem
    let active_share_count: Int
    var id: Int { media.id }
}

private struct DuplicatePair: Identifiable, Decodable {
    let id: Int
    let kind: DuplicateMatchKind
    var status: DuplicateReviewStatus
    let recommended_id: Int
    let copies: [DuplicateCopy]
}

private struct DuplicatePage: Decodable {
    var items: [DuplicatePair]
    let next_cursor: Int?
    var scanned: Int
    var total: Int
    let failed: Int
}

struct NativeDuplicateReviewView: View {
    private enum Scope: String {
        case pending, reviewed
    }

    let session: NativeSession
    let onUpdated: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var scope = Scope.pending
    @State private var page: DuplicatePage?
    @State private var comparisonPair: DuplicatePair?
    @State private var loading = false
    @State private var savingPairID: Int?
    @State private var actionError: (pairID: Int, message: String)?
    @State private var error = ""
    @State private var notice = ""
    @AccessibilityFocusState private var focusNotice: Bool

    var body: some View {
        List {
            Section {
                Picker("范围", selection: $scope) {
                    Text("待确认").tag(Scope.pending)
                    Text("已处理").tag(Scope.reviewed)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                .disabled(loading || savingPairID != nil)
                if let page {
                    Text("已检测 \(page.scanned) / \(page.total) 项影像")
                        .font(.subheadline).monospacedDigit().foregroundStyle(NativeTheme.secondaryText)
                    if page.failed > 0 {
                        Text("\(page.failed) 项检测失败，后台会重试。")
                            .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    }
                }
                if !notice.isEmpty {
                    Label(notice, systemImage: "checkmark.circle").accessibilityFocused($focusNotice)
                }
            }
            if !error.isEmpty {
                Section {
                    Text(error).foregroundStyle(NativeTheme.inputError)
                    Button("重新加载") { Task { await load() } }
                        .frame(minHeight: 44).disabled(savingPairID != nil)
                }
            }
            ForEach(page?.items ?? []) { pair in
                pairRow(pair)
            }
            if loading || (page == nil && error.isEmpty) {
                Section { ProgressView("正在加载检测结果…") }
            } else if let page, page.items.isEmpty, page.next_cursor == nil, error.isEmpty {
                Section {
                    if scope == .reviewed {
                        Label("还没有处理过的记录", systemImage: "checkmark.circle")
                    } else if page.scanned + page.failed < page.total {
                        Label("还有影像等待后台检测", systemImage: "magnifyingglass")
                    } else {
                        Label("目前没有待确认的影像", systemImage: "checkmark.circle")
                    }
                }
            }
            if let cursor = page?.next_cursor {
                Section {
                    Button("加载更多") { Task { await load(before: cursor) } }
                        .frame(minHeight: 44).disabled(loading || savingPairID != nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(NativeTheme.background)
        .navigationTitle("疑似重复")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: Binding(
            get: { comparisonPair != nil },
            set: { if !$0 { comparisonPair = nil } }
        )) {
            if let pair = comparisonPair {
                DuplicateComparisonView(session: session, pair: pair) { action in
                    try await apply(action, to: pair)
                } onTrashed: { id in
                    removeTrashed(id)
                    notice = "已移入回收站。"
                }
            }
        }
        .task { if page == nil { await load() } }
        .onChange(of: scope) { _ in
            page = nil
            notice = ""
            Task { await load() }
        }
        .onChange(of: notice) { if !$0.isEmpty { focusNotice = true } }
        .refreshable { await load() }
    }

    private func pairRow(_ pair: DuplicatePair) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                comparisonPair = pair
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(pair.kind.label).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold)).foregroundStyle(NativeTheme.secondaryText)
                            .accessibilityHidden(true)
                    }
                    HStack(spacing: 8) {
                        ForEach(pair.copies) { copy in
                            DuplicateThumbnail(session: session, media: copy.media).frame(height: 78)
                        }
                    }
                    .accessibilityHidden(true)
                    if pair.status != .pending {
                        Text(pair.status.label).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开对比影像")
            .accessibilityIdentifier("duplicate-pair-\(pair.id)")

            if pair.status == .pending {
                HStack(spacing: 8) {
                    ForEach(Array(pair.copies.enumerated()), id: \.element.id) { index, copy in
                        DuplicateKeepButton(copy: copy, number: index + 1) {
                            Task { await quickAction(.keep(copy.id), for: pair) }
                        }
                    }
                }
                let actionLayout = dynamicType.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                actionLayout {
                    Group {
                        if savingPairID == pair.id {
                            ProgressView("正在处理…")
                        } else {
                            Text("保留后，另一份移入回收站。").foregroundStyle(NativeTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Task { await quickAction(.review(.ignored), for: pair) }
                    } label: {
                        Text("忽略").fixedSize().frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .tint(NativeTheme.secondaryText)
                    .accessibilityHint("保留两份影像，并从待确认列表移除这组")
                    .accessibilityIdentifier("duplicate-ignore-\(pair.id)")
                }
                if let actionError, actionError.pairID == pair.id {
                    Text(actionError.message).font(.subheadline).foregroundStyle(NativeTheme.inputError)
                }
            }
        }
        .padding(.vertical, 6)
        .disabled(loading || savingPairID != nil)
    }

    private func quickAction(_ action: DuplicateAction, for pair: DuplicatePair) async {
        guard !loading, savingPairID == nil else { return }
        actionError = nil
        do {
            try await apply(action, to: pair)
        } catch {
            actionError = (pair.id, error.localizedDescription)
        }
    }

    private func apply(_ action: DuplicateAction, to pair: DuplicatePair) async throws {
        savingPairID = pair.id
        notice = ""
        defer { savingPairID = nil }
        let path = "/curation/duplicates/\(pair.id)"
        switch action {
        case let .review(status):
            try await session.write(path, method: "POST", json: ["status": status.rawValue])
            if scope == .pending {
                page?.items.removeAll { $0.id == pair.id }
            } else if let index = page?.items.firstIndex(where: { $0.id == pair.id }) {
                page?.items[index].status = status
            }
            notice = status.notice
        case let .keep(mediaID):
            let result: DuplicateKeepResult = try await session.post("\(path)/keep", json: ["media_id": mediaID])
            removeTrashed(result.trashed_id)
            notice = "已保留所选影像，另一份已移入回收站。"
        }
    }

    private func removeTrashed(_ id: Int) {
        page?.items.removeAll { $0.copies.contains { $0.id == id } }
        page?.scanned -= 1
        page?.total -= 1
        onUpdated()
    }

    private func load(before: Int? = nil) async {
        guard !loading, savingPairID == nil else { return }
        loading = true
        error = ""
        actionError = nil
        defer { loading = false }
        let cursor = before.map { "&before=\($0)" } ?? ""
        do {
            var result: DuplicatePage = try await session.get("/curation/duplicates?scope=\(scope.rawValue)\(cursor)", refresh: true)
            if before != nil { result.items = (page?.items ?? []) + result.items }
            page = result
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct DuplicateKeepButton: View {
    let copy: DuplicateCopy
    let number: Int
    let action: () -> Void

    var body: some View {
        let title = copy.media.media_type == "video" ? "保留此视频" : "保留这张"
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .tint(NativeTheme.accent)
        .accessibilityLabel("\(title)，版本 \(number)")
        .accessibilityHint("将另一份移入回收站")
        .accessibilityIdentifier("duplicate-keep-\(copy.id)")
    }
}

private struct DuplicateThumbnail: View {
    let session: NativeSession
    let media: NativeTimelineItem

    var body: some View {
        Color(.secondarySystemBackground)
            .overlay {
                if let file = media.primary {
                    NativeMediaImage(session: session, mediaID: media.id, fileID: file.id, showsStatus: false)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if media.media_type == "video" {
                    NativeVideoBadge(duration: media.videoDuration).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct DuplicateComparisonView: View {
    let session: NativeSession
    let pair: DuplicatePair
    let onAction: (DuplicateAction) async throws -> Void
    let onTrashed: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var previewing: NativeTimelineItem?
    @State private var saving = false
    @State private var error = ""

    var body: some View {
        List {
            Section {
                let layout = dynamicType.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                layout {
                    ForEach(Array(pair.copies.enumerated()), id: \.element.id) { index, copy in
                        copyDetails(copy, number: index + 1)
                    }
                }
                .padding(.vertical, 8)
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pair.kind.label)
                    Text("保留后，另一份移入回收站。").font(.footnote)
                }
                .foregroundStyle(NativeTheme.secondaryText)
            }
            Section {
                if pair.status != .duplicate {
                    Button("确认重复") { Task { await perform(.review(.duplicate)) } }.frame(minHeight: 44)
                }
                if pair.status != .different {
                    Button("标为不同影像") { Task { await perform(.review(.different)) } }.frame(minHeight: 44)
                }
                if pair.status == .pending {
                    Button("忽略") { Task { await perform(.review(.ignored)) } }.frame(minHeight: 44)
                }
            } footer: {
                Text("确认结果会保留两份影像。").foregroundStyle(NativeTheme.secondaryText)
            }
        }
        .tint(NativeTheme.accent)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(NativeTheme.background)
        .navigationTitle("对比影像")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .safeAreaInset(edge: .bottom) {
            if saving || !error.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    Group {
                        if saving { ProgressView("正在保存…") }
                        else { Text(error).foregroundStyle(NativeTheme.inputError) }
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .background(NativeTheme.background)
            }
        }
        .fullScreenCover(item: $previewing) { media in
            NativeMediaCollection(session: session, initial: media, items: pair.copies.map(\.media),
                profiles: media.children ?? [], onSaved: {}, onDeleted: { deleted in
                    previewing = nil
                    onTrashed(deleted.id)
                    dismiss()
                })
        }
    }

    private func copyDetails(_ copy: DuplicateCopy, number: Int) -> some View {
        let media = copy.media
        let isVideo = media.media_type == "video"
        let type = isVideo ? "视频" : (media.motion == nil ? "照片" : "实况照片")
        let people = (media.children ?? []).map { $0.nickname.isEmpty ? $0.name : $0.nickname }
        return VStack(alignment: .leading, spacing: 6) {
            Button { previewing = media } label: {
                DuplicateThumbnail(session: session, media: media).frame(height: 170)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览版本 \(number) 的\(type)")
            DuplicateKeepButton(copy: copy, number: number) {
                Task { await perform(.keep(copy.id)) }
            }
            Text("版本 \(number)  \(type)").font(.headline)
            if pair.recommended_id == media.id && pair.status != .different {
                Label("建议保留", systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(NativeTheme.accent)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let file = media.primary {
                    Text(file.original_filename).fontWeight(.medium).lineLimit(2)
                    Text(ByteCountFormatter.string(fromByteCount: file.file_size, countStyle: .file))
                }
                if let width = media.width, let height = media.height {
                    Text("\(width.formatted(.number.grouping(.never))) × \(height.formatted(.number.grouping(.never)))")
                        .monospacedDigit()
                }
                if media.time_unknown != true, media.taken_at_local != nil {
                    Text("拍摄于 \(media.previewDateTime)")
                } else {
                    Text("拍摄时间未知")
                }
                if let archiveDate = media.timeline_date {
                    Text("归档于 \(archiveDate)")
                }
                Text(people.isEmpty ? "未关联家人或宠物" : people.joined(separator: "、"))
                Text(copy.active_share_count == 0 ? "无有效分享链接" : "\(copy.active_share_count) 条有效分享链接")
                if let remark = media.remark, !remark.isEmpty { Text(remark) }
            }
            .font(.subheadline)
            .foregroundStyle(NativeTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func perform(_ action: DuplicateAction) async {
        guard !saving else { return }
        saving = true
        error = ""
        defer { saving = false }
        do {
            try await onAction(action)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
