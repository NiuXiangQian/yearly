import SwiftUI

private enum DuplicateReviewStatus: String, Decodable {
    case pending, duplicate, different

    var label: String {
        switch self {
        case .pending: return "待确认"
        case .duplicate: return "已确认重复"
        case .different: return "已标为不同"
        }
    }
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
    @State private var scope = Scope.pending
    @State private var page: DuplicatePage?
    @State private var loading = false
    @State private var error = ""
    @State private var notice = ""
    @AccessibilityFocusState private var focusNotice: Bool

    var body: some View {
        List {
            Section {
                Picker("范围", selection: $scope) {
                    Text("待确认").tag(Scope.pending)
                    Text("已确认").tag(Scope.reviewed)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                .disabled(loading)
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
                    Button("重新加载") { Task { await load() } }.frame(minHeight: 44)
                }
            }
            ForEach(page?.items ?? []) { pair in
                NavigationLink {
                    DuplicateComparisonView(session: session, pair: pair) { status in
                        notice = status == .duplicate ? "已确认重复，两份影像均已保留。" : "已标为不同影像。"
                        if scope == .pending {
                            page?.items.removeAll { $0.id == pair.id }
                        } else if let index = page?.items.firstIndex(where: { $0.id == pair.id }) {
                            page?.items[index].status = status
                        }
                    } onTrashed: { id in
                        page?.items.removeAll { $0.copies.contains { $0.id == id } }
                        page?.scanned -= 1
                        page?.total -= 1
                        notice = "已移入回收站。"
                        onUpdated()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(pair.copies) { copy in
                                DuplicateThumbnail(session: session, media: copy.media)
                                    .frame(height: 78)
                            }
                        }
                        .accessibilityHidden(true)
                        Text(pair.kind.label).font(.headline)
                        if pair.status != .pending {
                            Text(pair.status.label).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .accessibilityIdentifier("duplicate-pair-\(pair.id)")
            }
            if loading || (page == nil && error.isEmpty) {
                Section { ProgressView("正在加载检测结果…") }
            } else if let page, page.items.isEmpty, page.next_cursor == nil, error.isEmpty {
                Section {
                    if scope == .reviewed {
                        Label("还没有确认过的记录", systemImage: "checkmark.circle")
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
                        .frame(minHeight: 44).disabled(loading)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(NativeTheme.background)
        .navigationTitle("疑似重复")
        .navigationBarTitleDisplayMode(.inline)
        .task { if page == nil { await load() } }
        .onChange(of: scope) { _ in
            page = nil
            notice = ""
            Task { await load() }
        }
        .onChange(of: notice) { if !$0.isEmpty { focusNotice = true } }
        .refreshable { await load() }
    }

    private func load(before: Int? = nil) async {
        guard !loading else { return }
        loading = true
        error = ""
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
    let onReviewed: (DuplicateReviewStatus) -> Void
    let onTrashed: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var previewing: NativeTimelineItem?
    @State private var choosingTrash = false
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
                Text(pair.kind.label).foregroundStyle(NativeTheme.secondaryText)
            }
            Section {
                if pair.status != .duplicate {
                    Button("确认重复") { Task { await review(.duplicate) } }.frame(minHeight: 44)
                }
                if pair.status != .different {
                    Button("标为不同影像") { Task { await review(.different) } }.frame(minHeight: 44)
                }
            } footer: {
                Text("确认结果会保留两份影像。").foregroundStyle(NativeTheme.secondaryText)
            }
            Section {
                Button("选择要移入回收站的版本", role: .destructive) { choosingTrash = true }.frame(minHeight: 44)
                if saving { ProgressView("正在保存…") }
                if !error.isEmpty { Text(error).foregroundStyle(NativeTheme.inputError) }
            }
        }
        .tint(NativeTheme.accent)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(NativeTheme.background)
        .navigationTitle("对比影像")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .alert("选择一份影像移入回收站", isPresented: $choosingTrash) {
            ForEach(Array(pair.copies.enumerated()), id: \.element.id) { index, copy in
                Button("将版本 \(index + 1) 移入回收站", role: .destructive) { Task { await trash(copy) } }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("选中的影像可从回收站恢复。")
        }
        .nativeSheet(item: $previewing) { media in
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

    private func review(_ status: DuplicateReviewStatus) async {
        guard !saving else { return }
        saving = true
        error = ""
        defer { saving = false }
        do {
            try await session.write("/curation/duplicates/\(pair.id)", method: "POST", json: ["status": status.rawValue])
            onReviewed(status)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func trash(_ copy: DuplicateCopy) async {
        guard !saving else { return }
        saving = true
        error = ""
        defer { saving = false }
        do {
            try await session.write("/media/\(copy.id)", method: "DELETE", json: [:])
            onTrashed(copy.id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
