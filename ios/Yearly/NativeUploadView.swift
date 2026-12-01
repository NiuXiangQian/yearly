import SwiftUI
import PhotosUI

struct NativeUploadView: View {
    enum Destination { case timeline, recentUploads, batch([Int]), archive(NativeTimelineItem) }
    @ObservedObject var queue: UploadQueue
    @ObservedObject var session: NativeSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let profileRevision: Int
    @Binding var requestedDay: Date?
    let onTimeline: (Destination) -> Void
    @State private var account: UploadAccount?
    @State private var profiles: [UploadProfile] = []
    @State private var children: Set<Int> = []
    @State private var useArchiveDate = false
    @State private var archiveDate = Date()
    @State private var permissions = UploadPermissions()
    @State private var showPicker = false
    @State private var addingCount = 0
    @State private var excluded: Set<UUID> = []
    @State private var message = ""
    @State private var showingDuplicate = false
    @State private var duplicateToLocate: NativeTimelineItem?
    @State private var loadingAccount = false
    @State private var openingPicker = false
    @State private var loadedProfileRevision: Int?
    @State private var showingBatchSettings = false
    @State private var showFinished = false
    @State private var showingPreparationTasks = false
    @State private var listRevision = 0
    @State private var expandedTaskID: UUID?
    @State private var previewItem: UploadItem?
    @State private var warningConfirmation: Set<UUID>?
    @State private var deletingCache: UploadItem?

    private var chosenNames: String {
        let names = profiles.filter { children.contains($0.id) }.map(\.displayName)
        return names.isEmpty ? "暂不关联" : names.joined(separator: "、")
    }
    private var batchName: String { queue.batchNameDraft }
    private var batchNameError: String? {
        batchName.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 255
            ? "批次名称最多 255 个字符，请缩短后上传。" : nil
    }
    private var batchNameHistory: NativeInputHistory.Key { .account(.batchName, scope: session.cacheScope) }
    private var batchSettingsSummary: String {
        var details = [chosenNames]
        if useArchiveDate {
            details.insert("归档到 \(archiveDate.formatted(.dateTime.year().month().day()))", at: 0)
        }
        let title = batchName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !permissions.linkSharingAllowed { details.insert("禁止分享", at: 0) }
        if permissions.adminsOnly { details.insert("仅管理员可见", at: 0) }
        if !title.isEmpty { details.insert(title, at: 0) }
        return details.joined(separator: " · ")
    }
    private var items: [UploadItem] { queue.items(for: session) }
    private var ready: [UploadItem] { readyItems.filter { !excluded.contains($0.id) } }
    private var pending: [UploadItem] { items.filter { !$0.isTerminal } }
    private var finished: [UploadItem] {
        items.filter { $0.isTerminal && ($0.phase != .skipped || $0.hasVisibleDuplicateRecord) }
    }
    private var preparing: [UploadItem] { pending.filter { $0.phase == .selected || $0.phase == .preparing } }
    private var readyItems: [UploadItem] { pending.filter { $0.phase == .ready } }
    private var uploadingTasks: [UploadItem] { pending.filter { $0.phase == .uploading } }
    private var preparationTasks: [UploadItem] {
        guard showingPreparationTasks else { return [] }
        return preparing.filter { $0.phase == .preparing } + preparing.filter { $0.phase == .selected } + readyItems
    }
    private var queuedTasks: [UploadItem] { pending.filter { $0.phase == .queued } }
    private var remainingTasks: [UploadItem] {
        pending.filter { $0.phase == .paused || $0.phase == .failed || ($0.phase == .ready && !showingPreparationTasks) }
    }
    private var canAdd: Bool { account != nil && !openingPicker && addingCount == 0 }
    private var canUpload: Bool { account != nil && addingCount == 0 && !ready.isEmpty && batchNameError == nil }
    private var preparation: UploadQueue.Preparation? {
        guard let sample = queue.preparation,
              preparing.contains(where: { $0.id == sample.itemID && $0.phase == .preparing }) else { return nil }
        return sample
    }
    private var uploadItems: [UploadItem] {
        items.filter { $0.confirmed && !$0.duplicate && $0.phase != .cancelled &&
            (queue.uploadGroup.isEmpty ? !$0.isTerminal : queue.uploadGroup.contains($0.id)) }
    }
    private var batchResult: (title: String, detail: String, ids: [Int], success: Bool)? {
        let group = items.filter { queue.uploadGroup.contains($0.id) }
        guard !group.isEmpty, group.allSatisfy({ $0.isTerminal || $0.phase == .failed }) else { return nil }
        let completed = group.filter { $0.phase == .complete }
        let administratorsOnly = completed.filter { $0.permissions?.adminsOnly == true }.count
        let ids = completed.filter { account?.role == "admin" || $0.permissions?.adminsOnly != true }.compactMap(\.mediaID)
        let failures = group.filter { $0.phase == .failed }.count
        let skipped = group.filter { $0.phase == .skipped }.count
        let cancelled = group.filter { $0.phase == .cancelled }.count
        let title: String
        if failures > 0 { title = "上传结束，\(failures) 项失败" }
        else if !completed.isEmpty { title = "上传完成" }
        else if skipped > 0 { title = "本批已处理" }
        else { title = "本批已取消" }
        var detail = ["\(completed.count) 项上传成功"]
        if administratorsOnly > 0 { detail.append("\(administratorsOnly) 项仅管理员可见") }
        if skipped > 0 { detail.append("\(skipped) 项重复已跳过") }
        if cancelled > 0 { detail.append("\(cancelled) 项已取消") }
        return (title, detail.joined(separator: " · "), ids, failures == 0 && cancelled == 0)
    }
    private var uploadSize: Int64 { uploadItems.reduce(0) { $0 + $1.size } }
    private var sentBytes: Int64 { uploadItems.reduce(0) { $0 + queue.bytesSent($1) } }

    private func bytesLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func progressLabel(_ progress: ByteProgress) -> String {
        guard let total = progress.total else { return "\(bytesLabel(progress.processed)) · 总大小待确认" }
        return "\(bytesLabel(progress.processed)) / \(bytesLabel(total))"
    }

    @ViewBuilder private var preparationSection: some View {
        let preparingItems = preparing
        let ready = readyItems
        if !preparingItems.isEmpty || (showingPreparationTasks && !ready.isEmpty) {
            let readyBytes = ready.reduce(Int64(0)) { $0 + $1.size }
            let knownSizes = preparingItems.compactMap(\.sourceByteCount)
            let total = knownSizes.count == preparingItems.count ? readyBytes + knownSizes.reduce(0, +) : nil
            let progress = ByteProgress(processed: readyBytes + (preparation?.bytesRead ?? 0), total: total)
            let count = "\(ready.count) / \(ready.count + preparingItems.count) 项就绪"
            let read = "已读取 \(progressLabel(progress))"
            Section {
                Button {
                    withAnimation(reduceMotion ? nil : NativeMotion.spring) { showingPreparationTasks.toggle() }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("准备原件 · \(count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                            if let fraction = progress.fraction { ProgressView(value: fraction) }
                            else { ProgressView() }
                            Group {
                                if !preparingItems.isEmpty && progress.fraction == 1 { Text("原件已读取，正在校验") }
                                else if progress.total != nil, let sample = preparation {
                                    TimelineView(.periodic(from: .now, by: 1)) { context in
                                        if context.date.timeIntervalSince(sample.sampledAt) < 5,
                                           let seconds = progress.remainingTime(bytesPerSecond: sample.bytesPerSecond) {
                                            Text("\(read) · 预计剩余 \(ByteProgress.remainingTimeLabel(seconds))")
                                        } else { Text(read) }
                                    }
                                } else { Text(read) }
                            }.font(.caption).foregroundStyle(NativeTheme.secondaryText)
                        }
                        Image(systemName: showingPreparationTasks ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NativeTheme.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("准备原件")
                .accessibilityValue("\(count)，\(read)，\(showingPreparationTasks ? "已展开" : "已收起")")
                .accessibilityHint(showingPreparationTasks ? "收起准备任务列表" : "展开准备任务列表")
                .accessibilityIdentifier("upload-preparation-tasks")
                ForEach(preparationTasks) { taskRow($0) }
            }
            .listRowBackground(NativeTheme.background)
        }
    }

    @ViewBuilder private func uploadSummary(canPause: Bool, canResume: Bool) -> some View {
        let paused = !canPause && canResume
        let hasProgress = uploadSize > 0 && batchResult == nil
        if canPause || canResume || hasProgress {
            let group = uploadItems
            let active = group.filter { $0.phase == .queued || $0.phase == .uploading }
            let blocked = group.contains { [.paused, .failed].contains($0.phase) }
            let progress = ByteProgress(processed: sentBytes, total: uploadSize)
            let fraction = progress.fraction ?? 0
            let sending = active.filter { $0.phase == .uploading }.count
            let title = if paused { "上传已暂停" }
                        else if sending > 1 { "\(sending) 项同时上传" }
                        else { "上传进度" }
            let percent = fraction.formatted(.percent.precision(.fractionLength(0...1)))
            VStack(alignment: .leading, spacing: 6) {
                Text(hasProgress ? "\(title) · \(percent)" : title)
                    .font(.subheadline.weight(.semibold))
                if let name = UploadItem.commonBatchName(in: pending.filter(\.confirmed)) {
                    Text("批次：\(name)").font(.subheadline)
                }
                if hasProgress {
                    ProgressView(value: fraction)
                        .accessibilityLabel("上传进度")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("已上传 \(progressLabel(progress))")
                        if active.isEmpty && blocked && !paused { Text("上传已中断，继续后显示剩余时间") }
                        else if !active.isEmpty {
                            let activeProgress = ByteProgress(processed: active.reduce(0) { $0 + queue.bytesSent($1) },
                                                              total: active.reduce(0) { $0 + $1.size })
                            let activity = queue.uploadActivity(for: active)
                            if activeProgress.processed == activeProgress.total {
                                Text(blocked ? "进行中任务已发完数据 · \(activity)" : "已发完数据 · \(activity)")
                            } else {
                                let remaining = blocked ? "进行中任务预计剩余" : "预计剩余"
                                TimelineView(.periodic(from: .now, by: 1)) { _ in
                                    if let rate = queue.uploadRate, let seconds = activeProgress.remainingTime(bytesPerSecond: rate) {
                                        Text("\(bytesLabel(Int64(rate)))/秒 · \(remaining) \(ByteProgress.remainingTimeLabel(seconds)) · \(activity)")
                                            .monospacedDigit()
                                    } else {
                                        Text("估算剩余时间… · \(activity)")
                                    }
                                }
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(NativeTheme.secondaryText)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var uploadActionLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
    }
    @ViewBuilder private var completionBanner: some View {
        if let result = batchResult {
            let tint: Color = result.success ? .green : .orange
            VStack(alignment: .leading, spacing: 10) {
                Label(result.title, systemImage: result.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.title3.bold()).foregroundStyle(tint)
                    .accessibilityAddTraits(.isHeader)
                Text(result.detail).font(.subheadline)
                photoPickerButton("继续上传", fullWidth: true)
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .accessibilityIdentifier("upload-continue")
                if !result.ids.isEmpty {
                    Button {
                        onTimeline(result.ids.count <= 5 ? .batch(result.ids) : .recentUploads)
                    } label: {
                        Label(result.ids.count <= 5 ? "查看刚上传的影像" : "按上传时间查看", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NativeActionStyle(kind: .secondary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }
    private var addMediaButton: some View {
        photoPickerButton("添加照片与视频")
            .accessibilityIdentifier("upload-add-media")
    }

    private func photoPickerButton(_ title: LocalizedStringKey, fullWidth: Bool = false) -> some View {
        Button { Task { await choosePhotos() } } label: {
            Label(title, systemImage: "plus")
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .disabled(!canAdd)
    }

    private var taskFilters: some View {
        HStack(spacing: 4) {
            taskFilter("当前", count: pending.count, finished: false)
            taskFilter("已结束", count: finished.count, finished: true)
        }
        .padding(4)
        .background(NativeTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private func taskFilter(_ title: String, count: Int, finished: Bool) -> some View {
        let selected = showFinished == finished
        return Button {
            if !selected { showTasks(finished: finished) }
        } label: {
            Text("\(title) \(count)")
                .monospacedDigit()
                .foregroundStyle(selected ? NativeTheme.accent : NativeTheme.secondaryText)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(NativeActionStyle(kind: selected ? .secondary : .quiet, compact: true))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(finished ? "upload-finished-tasks" : "upload-current-tasks")
    }

    private var hasLimitedAccess: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited }

    private func taskMenu(cancellableUploads: Set<UUID>) -> some View {
        Menu {
            if !showFinished {
                Section {
                    if !cancellableUploads.isEmpty {
                        Button { restoreSelection(cancellableUploads) } label: {
                            Label("取消上传", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(!session.canEdit)
                        .accessibilityHint("将正在上传、排队和暂停的文件退回待上传")
                        .accessibilityIdentifier("upload-cancel-queue")
                    }
                    if pending.contains(where: { $0.phase.canPause }) {
                        Button { queue.pauseAll() } label: { Label("全部暂停", systemImage: "pause.circle") }
                    }
                }
            }
            if hasLimitedAccess {
                Button { presentLimitedPicker() } label: { Label("管理允许访问的照片", systemImage: "photo.on.rectangle") }
            }
            Button { IOSUploadNotifications.requestPermission(openSettingsOtherwise: true) } label: {
                Label("后台上传提醒", systemImage: "bell")
            }
        } label: {
            Label("任务操作", systemImage: "ellipsis.circle")
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("upload-task-menu")
    }

    private var currentStatus: some View {
        let interrupted = pending.filter { $0.phase == .failed || ($0.phase == .paused && !$0.confirmed) }
        return Section {
            if addingCount > 0 {
                ProgressView("正在加入 \(addingCount) 项…")
            } else if openingPicker {
                ProgressView("正在打开系统相册…")
            } else if loadingAccount && account == nil {
                ProgressView("正在读取登录状态…")
            }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(NativeTheme.inputError) }
            if !queue.error.isEmpty { Text(queue.error).font(.footnote).foregroundStyle(NativeTheme.inputError) }
            if account == nil && !loadingAccount {
                Button("刷新登录状态") { Task { await loadAccount() } }
            }
            if !interrupted.isEmpty {
                Button {
                    IOSUploadNotifications.requestPermission()
                    queue.retryInterrupted(ids: Set(interrupted.map(\.id)))
                } label: {
                    Label("全部重试（\(interrupted.count) 项）", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(NativeActionStyle(compact: true))
                .disabled(!session.canEdit)
                .accessibilityIdentifier("upload-retry-all")
            }
            duplicateButton
        }
        .listRowBackground(NativeTheme.background)
    }

    @ViewBuilder private var duplicateButton: some View {
        let count = items.lazy.filter(\.hasVisibleDuplicateRecord).count
        if count > 0 {
            Button { showingDuplicate = true } label: {
                HStack(spacing: 8) {
                    Label("重复文件 · \(count) 项", systemImage: "square.on.square")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NativeTheme.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看重复文件及归档位置")
            .accessibilityIdentifier("upload-duplicates")
        }
    }

    private var emptyQueue: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.title2)
                .foregroundStyle(NativeTheme.accent)
                .accessibilityHidden(true)
            Text("当前没有任务").font(.title3.weight(.semibold))
            addMediaButton.buttonStyle(NativeActionStyle(kind: .primary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(NativeTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .padding(.vertical, 8)
        .listRowBackground(NativeTheme.background)
        .listRowSeparator(.hidden)
    }

    private var batchActions: some View {
        let compact = verticalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize
        let layout = compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 6))
        return VStack(spacing: 0) {
            Divider()
            layout {
                Button {
                    showingBatchSettings = true
                } label: {
                    if compact {
                        Image(systemName: batchNameError == nil ? "slider.horizontal.3" : "exclamationmark.circle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(batchNameError == nil ? NativeTheme.accent : NativeTheme.inputError)
                            .frame(width: 48, height: 48)
                            .background(NativeTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                    } else {
                        HStack(spacing: 10) {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(NativeTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("批次设置").font(.subheadline.weight(.semibold))
                                Text(batchNameError ?? batchSettingsSummary)
                                    .font(.caption)
                                    .foregroundStyle(batchNameError == nil ? NativeTheme.secondaryText : NativeTheme.inputError)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NativeTheme.secondaryText)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("批次设置")
                .accessibilityValue(batchNameError ?? batchSettingsSummary)
                .accessibilityIdentifier("upload-batch-settings")
                if !readyItems.isEmpty {
                    let count = ready.count
                    Button { requestUpload() } label: {
                        Text(count == 0 ? "选择要上传的文件" : "上传\(preparing.isEmpty ? "所选" : "已就绪的") \(count) 项")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .disabled(!canUpload)
                    .accessibilityIdentifier("upload-start")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .background(NativeTheme.surface)
    }

    private var batchSettings: some View {
        NavigationStack {
            Form {
                Section {
                    NativeBatchNameField(session: session, name: $queue.batchNameDraft, error: batchNameError)
                    Toggle("设置本批归档日期", isOn: $useArchiveDate)
                    if useArchiveDate {
                        DatePicker("归档日期", selection: $archiveDate, displayedComponents: .date)
                            .accessibilityIdentifier("upload-archive-date")
                    }
                }
                .listRowBackground(NativeTheme.surface)
                Section {
                    UploadPermissionControls(permissions: $permissions)
                } header: {
                    Text("上传权限")
                } footer: {
                    Text(UploadPermissionControls.explanation)
                }
                .listRowBackground(NativeTheme.surface)
                Section {
                    NativeProfilePickerLink(title: "关联人物与宠物", session: session, profiles: profiles,
                        selection: Binding(get: { children }, set: {
                            selectPeople($0)
                            UISelectionFeedbackGenerator().selectionChanged()
                        }), emptyLabel: "暂不关联", emptySymbol: "house")
                }
                .listRowBackground(NativeTheme.surface)
            }
            .navigationTitle("批次设置")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(NativeTheme.background)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if batchNameError == nil { NativeInputHistory.shared.record(batchName, for: batchNameHistory) }
                        showingBatchSettings = false
                    }
                }
            }
        }
    }

    private func taskProgress(_ item: UploadItem) -> ByteProgress? {
        if item.phase == .preparing {
            let sample = queue.preparation
            let bytesRead = sample?.itemID == item.id ? sample?.bytesRead ?? 0 : 0
            return ByteProgress(processed: bytesRead, total: item.sourceByteCount)
        }
        guard item.confirmed, !item.duplicate, item.phase != .cancelled, item.size > 0 else { return nil }
        return ByteProgress(processed: queue.bytesSent(item), total: item.size)
    }

    private func taskRow(_ item: UploadItem) -> some View {
        let size = item.resources.isEmpty ? item.sourceByteCount : item.size
        let progress = taskProgress(item)
        let isActive = item.phase == .preparing || item.phase == .uploading
        let isExcluded = item.phase == .ready && excluded.contains(item.id)
        let status: String
        switch item.phase {
        case .selected: status = "等待准备"
        case .preparing: status = "准备中"
        case .ready: status = isExcluded ? "未选入本批" : "待上传"
        case .queued: status = "排队上传"
        case .uploading: status = item.message.isEmpty ? item.phase.label : item.message
        case .complete: status = "已上传"
        default: status = item.phase.label
        }
        let statusColor = item.phase == .failed ? NativeTheme.inputError : isActive ? NativeTheme.accent : NativeTheme.secondaryText
        let detail = isActive
            ? progress?.fraction?.formatted(.percent.precision(.fractionLength(0)))
            : size.map(bytesLabel)
        let expanded = expandedTaskID == item.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { previewItem = item } label: {
                    UploadTaskThumbnail(item: item, queue: queue, session: session)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览 \(item.name)")
                .accessibilityValue(item.mediaTypeIndicator?.title ?? "")
                Button {
                    withAnimation(reduceMotion ? nil : NativeMotion.spring) {
                        expandedTaskID = expanded ? nil : item.id
                    }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            Text(detail.map { "\(status) · \($0)" } ?? status)
                                .font(.caption)
                                .foregroundStyle(statusColor)
                            if let progress, isActive || expanded {
                                ProgressView(value: progress.fraction)
                                    .progressViewStyle(.linear)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !item.warning.isEmpty {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 14))
                                .foregroundStyle(NativeTheme.secondaryText)
                                .accessibilityLabel("有原件说明")
                        }
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NativeTheme.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "已展开" : "已收起")
                .accessibilityHint(expanded ? "收起任务详情" : "展开任务详情")
                if item.phase == .ready {
                    Button {
                        if isExcluded { excluded.remove(item.id) } else { excluded.insert(item.id) }
                    } label: {
                        Image(systemName: isExcluded ? "circle" : "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(isExcluded ? NativeTheme.secondaryText : NativeTheme.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExcluded ? "选择 \(item.name) 上传" : "取消选择 \(item.name)")
                    .accessibilityAddTraits(isExcluded ? [] : .isSelected)
                }
            }
            if expanded {
                Divider()
                taskDetails(item, progress: progress)
                    .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 52)
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(NativeTheme.background)
        .listRowSeparatorTint(NativeTheme.line)
    }

    @ViewBuilder private func taskDetails(_ item: UploadItem, progress: ByteProgress?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name).font(.subheadline.weight(.semibold))
            if (item.confirmed || item.requestStarted) && !item.hasDuplicateResult && !item.batchName.isEmpty {
                Text("批次：\(item.batchName)").font(.caption)
            }
            if let indicator = item.mediaTypeIndicator {
                Label(indicator.title, systemImage: indicator.symbol).font(.caption)
            }
            let size = item.resources.isEmpty ? item.sourceByteCount : item.size
            Text(size.map(bytesLabel) ?? "大小：待读取").font(.caption)
            Text("拍摄：\(item.captureDate ?? "未知")").font(.caption)
            if let day = item.albumArchiveDay() {
                Text("相册日期：\(day)").font(.caption).foregroundStyle(.secondary)
            }
            if item.permissions?.adminsOnly == true {
                Label("仅管理员可见", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
            if item.permissions?.linkSharingAllowed == false {
                Text("禁止分享").font(.caption).foregroundStyle(.secondary)
            }
            if !item.warning.isEmpty { Text(item.warning).font(.caption).foregroundStyle(.orange) }
            if let progress {
                Text(item.phase == .preparing ? "已读取 \(progressLabel(progress))" : "已上传 \(progressLabel(progress))")
                    .font(.caption)
            }
            if !item.message.isEmpty {
                Text(item.message).font(.caption).foregroundStyle(item.phase == .failed ? NativeTheme.inputError : NativeTheme.secondaryText)
            }
            if item.canRestoreSelection {
                uploadActionLayout {
                    Button { restoreSelection([item.id]) } label: {
                        Label("恢复选择", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(UploadTaskActionStyle(emphasized: true))
                    .disabled(!session.canEdit)
                    Button(role: .destructive) { deletingCache = item } label: {
                        Label("删除缓存", systemImage: "trash")
                    }
                    .buttonStyle(UploadTaskActionStyle())
                }
            } else if !item.isTerminal {
                if item.phase == .ready && item.requestStarted {
                    Text("再次上传时沿用原归档设置、权限和已传分片。")
                        .font(.caption).foregroundStyle(NativeTheme.secondaryText)
                }
                uploadActionLayout {
                    if [.paused, .failed].contains(item.phase) {
                        Button(item.phase == .failed ? "重试" : "继续") {
                            IOSUploadNotifications.requestPermission()
                            queue.resume(item.id)
                        }
                        .buttonStyle(UploadTaskActionStyle(emphasized: true))
                        .disabled(!session.canEdit)
                    } else if item.phase != .ready {
                        Button("暂停") { queue.pause(item.id) }
                            .buttonStyle(UploadTaskActionStyle(emphasized: true))
                    }
                    Button {
                        if item.confirmed { restoreSelection([item.id]) }
                        else { queue.cancelSelection(item.id) }
                    } label: {
                        Label(item.confirmed ? "取消上传" : "取消任务", systemImage: item.confirmed ? "arrow.uturn.backward" : "xmark")
                    }
                    .buttonStyle(UploadTaskActionStyle())
                    .disabled(!session.canEdit)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func taskList(canPause: Bool, canResume: Bool) -> some View {
        let current = pending
        return List {
            if showFinished || (current.isEmpty && addingCount == 0) {
                completionBanner
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparator(.hidden)
            }
            if showFinished {
                duplicateButton.listRowBackground(NativeTheme.background)
                if finished.isEmpty {
                    Text("暂无已结束的任务")
                        .foregroundStyle(NativeTheme.secondaryText)
                        .listRowBackground(NativeTheme.background)
                }
                ForEach(finished.reversed()) { taskRow($0) }
                Button("查看家庭时间线") { onTimeline(.timeline) }
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparator(.hidden)
            } else {
                currentStatus
                if current.isEmpty && addingCount == 0 && !openingPicker && batchResult == nil {
                    emptyQueue
                }
                uploadSummary(canPause: canPause, canResume: canResume).listRowBackground(NativeTheme.background)
                ForEach(uploadingTasks) { taskRow($0) }
                preparationSection
                ForEach(queuedTasks) { taskRow($0) }
                ForEach(remainingTasks) { taskRow($0) }
            }
        }
        .id(listRevision)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await loadAccount() }
    }

    var body: some View {
        let activeUploads = queue.activeConfirmedUploadIDs
        let pausedUploads = queue.pausedConfirmedUploadIDs
        let canPause = !activeUploads.isEmpty
        let canResume = !pausedUploads.isEmpty
        return NavigationStack {
            VStack(spacing: 0) {
                taskFilters
                taskList(canPause: canPause, canResume: canResume)
            }
            .navigationTitle("上传任务")
            .navigationBarTitleDisplayMode(.inline)
            .background(NativeTheme.background)
            .tint(NativeTheme.accent)
            .toolbar {
                if !showFinished && (canPause || canResume) {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            if canPause { queue.pauseUploads() }
                            else {
                                IOSUploadNotifications.requestPermission()
                                queue.resumePausedUploads()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: canPause ? "pause.fill" : "play.fill")
                                Text(canPause ? "暂停" : "继续")
                            }
                            .font(.callout.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .disabled(!session.canEdit)
                        .accessibilityLabel(canPause ? "暂停上传" : "继续上传")
                        .accessibilityHint(canPause ? "暂停正在上传和排队的文件" : "继续所有已暂停的上传任务")
                        .accessibilityIdentifier(canPause ? "upload-pause-queue" : "upload-resume-queue")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    taskMenu(cancellableUploads: activeUploads.union(pausedUploads))
                    if showFinished || !pending.isEmpty || batchResult != nil || addingCount > 0 {
                        addMediaButton.labelStyle(.iconOnly)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !showFinished && account != nil && (useArchiveDate || pending.isEmpty || pending.contains(where: { !$0.confirmed })) {
                    batchActions
                }
            }
            .fullScreenCover(item: $previewItem) { item in
                let active = items.first { $0.id == item.id } ?? item
                let pages = showFinished ? Array(finished.reversed()) : uploadingTasks + preparationTasks + queuedTasks + remainingTasks
                UploadTaskPreview(initial: active, items: pages, queue: queue, session: session)
            }
            .nativeSheet(isPresented: $showingBatchSettings) {
                batchSettings
            }
            .confirmationDialog("删除本机缓存后，上传需重新选择原件", isPresented: Binding(get: { deletingCache != nil }, set: { if !$0 { deletingCache = nil } }), titleVisibility: .visible) {
                if let item = deletingCache { Button("删除缓存", role: .destructive) { queue.cancel(item.id); deletingCache = nil } }
            }
            .sheet(isPresented: $showingDuplicate, onDismiss: {
                if let item = duplicateToLocate {
                    duplicateToLocate = nil
                    onTimeline(.archive(item))
                }
            }) {
                UploadDuplicateList(queue: queue, session: session) { item in
                    duplicateToLocate = item
                    showingDuplicate = false
                }
            }
            .onChange(of: batchResult?.title) { title in
                if let title { UIAccessibility.post(notification: .announcement, argument: title) }
            }
            .task(id: requestedDay) {
                if let day = requestedDay {
                    archiveDate = day
                    useArchiveDate = true
                    showTasks(finished: false)
                    requestedDay = nil
                }
            }
            .task(id: profileRevision) {
                queue.configure(session: session)
                if loadedProfileRevision != profileRevision { await loadAccount() }
            }
            .sheet(isPresented: $showPicker) {
                NativePhotoPicker(onFinish: addSelectedMedia)
            }
            .alert("部分原件有说明", isPresented: Binding(
                get: { warningConfirmation != nil },
                set: { if !$0 { warningConfirmation = nil } }
            ), presenting: warningConfirmation) { ids in
                Button("继续上传") { startUpload(ids) }
                Button("返回检查", role: .cancel) { }
            } message: { _ in
                Text("部分文件包含编辑版本或元数据提示。可返回任务列表，展开对应文件查看。")
            }
        }
    }

    private func showTasks(finished: Bool) {
        showFinished = finished
        expandedTaskID = nil
        listRevision += 1
    }

    private func restoreSelection(_ ids: Set<UUID>) {
        excluded.subtract(ids)
        queue.restoreSelection(ids)
        if showFinished { showTasks(finished: false) }
    }

    private func addSelectedMedia(_ identifiers: [String], unavailable: Int) {
        showPicker = false
        guard !identifiers.isEmpty || unavailable > 0 else { return }
        message = unavailable > 0 ? "有 \(unavailable) 项无法读取，请调整照片权限后重新选择。" : ""
        showTasks(finished: false)
        guard let account, !identifiers.isEmpty else { return }
        addingCount = identifiers.count
        Task {
            await queue.add(identifiers: identifiers, account: account)
            addingCount = 0
            if !showFinished { listRevision += 1 }
        }
    }

    private func requestUpload() {
        guard canUpload else { return }
        let selected = ready
        let ids = Set(selected.map(\.id))
        if selected.contains(where: { !$0.warning.isEmpty }) { warningConfirmation = ids }
        else { startUpload(ids) }
    }

    private func startUpload(_ ids: Set<UUID>) {
        guard account != nil, batchNameError == nil else { return }
        NativeInputHistory.shared.record(batchName, for: batchNameHistory)
        IOSUploadNotifications.requestPermission()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        queue.confirm(ids: ids, childIDs: Array(children), batchName: batchName,
                      archiveDate: useArchiveDate ? formatter.string(from: archiveDate) : nil, permissions: permissions)
    }

    private func selectPeople(_ ids: Set<Int>) {
        guard let account, account.id == session.account?.id else { return }
        children = ids.intersection(Set(profiles.map(\.id)))
        UploadPreferences(site: session.site, ownerID: account.id).saveProfiles(children)
    }
    private func loadAccount() async {
        guard !loadingAccount, let expectedOwner = session.account?.id else { return }
        loadingAccount = true
        defer { loadingAccount = false }
        do {
            async let currentRequest: UploadAccount = session.get("/auth/me")
            async let profilesRequest: [UploadProfile] = session.get("/children", refresh: true)
            let (current, loaded) = try await (currentRequest, profilesRequest)
            try Task.checkCancellation()
            guard current.id == expectedOwner, session.account?.id == expectedOwner,
                  ["admin", "member"].contains(current.role) else {
                account = nil
                throw UploadFailure(message: "当前账号没有上传权限，请重新登录。")
            }
            let remembered = UploadPreferences(site: session.site, ownerID: current.id)
                .restoreProfiles(validIDs: Set(loaded.map(\.id)))
            account = current; profiles = loaded; children = remembered
            loadedProfileRevision = profileRevision; message = ""
        } catch {
            if Task.isCancelled { return }
            message = error is URLError ? "无法连接家庭站点，请检查网络。已保存的人物选择不会丢失。" : error.localizedDescription
        }
    }
    private func choosePhotos() async {
        guard canAdd, !showPicker else { return }
        openingPicker = true
        defer { openingPicker = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            message = "读取未修改原件需要照片访问权限。请在设置 → Yearly → 照片中允许访问所选照片。"
            if showFinished { showTasks(finished: false) }
            return
        }
        showPicker = true
    }
    private func presentLimitedPicker() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              var controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }
}

private struct UploadTaskActionStyle: ButtonStyle {
    var emphasized = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let tint = configuration.role == .destructive ? NativeTheme.inputError :
            (emphasized ? NativeTheme.accent : NativeTheme.secondaryText)
        configuration.label
            .font(.subheadline.weight(emphasized ? .semibold : .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(emphasized ? NativeTheme.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
    }
}

private struct UploadDuplicateList: View {
    @ObservedObject var queue: UploadQueue
    @ObservedObject var session: NativeSession
    let onLocate: (NativeTimelineItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var previewItem: UploadItem?
    @State private var confirmingClear = false
    @State private var clearFailed = false

    var body: some View {
        let items = queue.items(for: session)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let duplicates = items.reversed().filter(\.hasVisibleDuplicateRecord)
        return NavigationStack {
            List(duplicates) { item in
                UploadDuplicateRow(item: item, original: item.originalTask(in: byID), queue: queue, session: session,
                                   onPreview: { previewItem = $0 }, onLocate: onLocate)
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparatorTint(NativeTheme.line)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(NativeTheme.background)
            .navigationTitle("重复文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if !duplicates.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("清除记录") { confirmingClear = true }
                    }
                }
            }
            .alert("清除 \(duplicates.count) 项重复记录？", isPresented: $confirmingClear) {
                Button("取消", role: .cancel) { }
                Button("清除记录", role: .destructive) {
                    do {
                        try queue.clearDuplicateRecords(for: session)
                        dismiss()
                    } catch {
                        clearFailed = true
                    }
                }
            } message: {
                Text("仅清除本机显示的重复记录。原件、时间线和待处理任务都会保留。")
            }
            .alert("无法清除重复记录", isPresented: $clearFailed) {
                Button("好", role: .cancel) { }
            } message: {
                Text("本机记录保存失败，请重试。")
            }
            .fullScreenCover(item: $previewItem) { item in
                let pages = duplicates.map { duplicate in
                    var preview = duplicate
                    preview.mediaID = duplicate.originalTask(in: byID).archivedMediaID
                    return preview
                }
                UploadTaskPreview(initial: item, items: pages, queue: queue, session: session)
            }
        }
        .tint(NativeTheme.accent)
    }
}

private struct UploadDuplicateRow: View {
    let item: UploadItem
    let original: UploadItem
    let queue: UploadQueue
    let session: NativeSession
    let onPreview: (UploadItem) -> Void
    let onLocate: (NativeTimelineItem) -> Void
    @State private var archive: NativeTimelineItem?
    @State private var folderName: String?
    @State private var archiveError: String?

    var body: some View {
        let mediaID = original.archivedMediaID
        var preview = item
        preview.mediaID = mediaID
        return HStack(alignment: .top, spacing: 8) {
            Button { onPreview(preview) } label: {
                UploadTaskThumbnail(item: preview, queue: queue, session: session)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览 \(item.name)")
            .accessibilityValue(item.mediaTypeIndicator?.title ?? "")
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.subheadline.weight(.semibold))
                VStack(alignment: .leading, spacing: 4) {
                    if let mediaID {
                        if let archive, archive.id == mediaID {
                            let path = ["时间线", archive.day, folderName].compactMap { $0 }.joined(separator: " / ")
                            Text("已上传至 \(path)")
                            if let batch = archive.batch_name, !batch.isEmpty { Text("批次 \(batch)") }
                            if let name = archive.primary?.original_filename, name != item.name { Text("已上传文件 \(name)") }
                            Button { onLocate(archive) } label: { Label("定位时间线", systemImage: "scope") }
                                .buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                        } else if let archiveError {
                            Text(archiveError)
                            Button("重试读取归档") { Task { await loadArchive(mediaID) } }
                                .buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                        } else {
                            ProgressView("正在读取归档位置…")
                        }
                    } else if case .pendingServerTask = original.duplicateSource {
                        Text("站点已有相同文件的未完成上传")
                    } else if case .unavailable = original.duplicateSource {
                        Text("已有相同原件，当前账号无法查看归档位置")
                    } else if original.id != item.id {
                        Text("本机原任务 · \(original.phase.label)")
                        if original.name != item.name { Text(original.name) }
                    } else {
                        Text("与本机上传任务重复")
                    }
                }
                .font(.footnote)
                .foregroundStyle(NativeTheme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .task(id: mediaID) {
            if let mediaID { await loadArchive(mediaID) }
        }
    }

    private func loadArchive(_ mediaID: Int) async {
        archiveError = nil
        do {
            let media: NativeTimelineItem = try await session.get("/media/\(mediaID)", refresh: true)
            archive = media
            folderName = nil
            if let folderID = media.folder_id {
                let folders: [NativeFolder]? = try? await session.get("/folders?day=\(media.day)")
                folderName = folders?.first(where: { $0.id == folderID })?.name
            }
        } catch {
            guard !Task.isCancelled else { return }
            archive = nil
            let status = (error as? NativeAPIError)?.status
            archiveError = status == 404 || status == 403 ? "归档记录已移除或无权查看" : "暂时无法读取归档位置"
        }
    }
}

private struct NativePhotoPicker: UIViewControllerRepresentable {
    let onFinish: ([String], Int) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 0
        // Ordered selection disables the system swipe-to-select gesture.
        configuration.selection = .default
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) { }
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onFinish: ([String], Int) -> Void
        init(onFinish: @escaping ([String], Int) -> Void) { self.onFinish = onFinish }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let identifiers = results.compactMap(\.assetIdentifier)
            onFinish(identifiers, results.count - identifiers.count)
        }
    }
}
