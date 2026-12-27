import SwiftUI
import PhotosUI

struct NativeUploadView: View {
    private enum Stage: String, CaseIterable {
        case selection = "待上传"
        case transfers = "上传任务"
        case history = "已结束"
    }

    private struct ProfileConfirmation {
        let ids: Set<UUID>
        let includePreparing: Bool
    }

    @ObservedObject var queue: UploadQueue
    @ObservedObject var session: NativeSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let profileRevision: Int
    @Binding var requestedDay: Date?
    let onTimeline: () -> Void
    @State private var album: NativeAlbumRoute?
    @State private var account: UploadAccount?
    @State private var profiles: [UploadProfile] = []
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
    @State private var stage: Stage?
    @State private var showingPreparationTasks = false
    @State private var expandedInterruptions: Set<UploadPhase> = []
    @State private var listRevision = 0
    @State private var expandedTaskID: UUID?
    @State private var previewItem: UploadItem?
    @State private var warningConfirmation: Set<UUID>?
    @State private var profileConfirmation: ProfileConfirmation?
    @State private var deletingCache: UploadItem?

    private var draft: UploadQueue.BatchDraft { queue.batchDraft }
    private var draftBinding: Binding<UploadQueue.BatchDraft> {
        Binding(get: { queue.batchDraft }, set: { queue.updateBatchDraft($0) })
    }
    private var batchName: String { draft.name }
    private var batchNameError: String? {
        batchName.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 255
            ? "批次名称最多 255 个字符，请缩短后上传。" : nil
    }
    private var batchNameHistory: NativeInputHistory.Key { .account(.batchName, scope: session.cacheScope) }
    private var batchSettingsSummary: String {
        var details: [String] = []
        if draft.useArchiveDate {
            details.insert("归档到 \(draft.archiveDate.formatted(.dateTime.year().month().day()))", at: 0)
        }
        let title = batchName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.permissions.linkSharingAllowed { details.insert("禁止外链分享", at: 0) }
        if draft.permissions.adminsOnly { details.insert("仅管理员可见", at: 0) }
        if !title.isEmpty { details.insert(title, at: 0) }
        if draft.uploadWhilePreparing { details.insert("边准备边上传", at: 0) }
        return details.isEmpty ? "使用默认设置" : details.joined(separator: " · ")
    }
    private var items: [UploadItem] { queue.items(for: session) }
    private var pending: [UploadItem] { items.filter { !$0.isTerminal } }
    private var selections: [UploadItem] { pending.filter { !$0.confirmed } }
    private var transfers: [UploadItem] { pending.filter(\.confirmed) }
    private var currentStage: Stage { stage ?? (transfers.isEmpty ? .selection : .transfers) }
    private var finished: [UploadItem] {
        items.filter { $0.isTerminal && ($0.phase != .skipped || $0.hasVisibleDuplicateRecord) }
    }
    private var preparing: [UploadItem] {
        selections.filter { $0.phase == .preparing } + selections.filter { $0.phase.isPendingPreparation }
    }
    private var readyItems: [UploadItem] { selections.reversed().filter { $0.phase == .ready } }
    private var uploadCandidates: [UploadItem] { draft.uploadWhilePreparing ? readyItems + preparing : readyItems }
    private var selectedUploads: [UploadItem] { uploadCandidates.filter { !excluded.contains($0.id) } }
    private var selectedReadyUploads: [UploadItem] { readyItems.filter { !excluded.contains($0.id) } }
    private var activeTransfers: [UploadItem] {
        transfers.filter { $0.phase == .uploading } + transfers.filter { $0.phase == .queued }
    }
    private var preparingTransfers: [UploadItem] { transfers.filter { $0.phase.needsPreparation } }
    private var awaitingApproval: [UploadItem] { transfers.filter(\.awaitsOriginalApproval) }
    private var interruptionTasks: [UploadItem] {
        let tasks = currentStage == .selection ? selections : transfers
        return tasks.filter { $0.phase == .failed } + tasks.filter { $0.phase == .paused }
    }
    private var visibleTasks: [UploadItem] {
        let interruptions = interruptionTasks.filter { expandedInterruptions.contains($0.phase) }
        switch currentStage {
        case .selection: return (showingPreparationTasks ? preparing : []) + interruptions + readyItems
        case .transfers: return interruptions + activeTransfers + awaitingApproval + preparingTransfers
        case .history: return Array(finished.reversed())
        }
    }
    private var canAdd: Bool { account != nil && !openingPicker && addingCount == 0 }
    private var canUpload: Bool { account != nil && session.canEdit && addingCount == 0 && !selectedUploads.isEmpty && batchNameError == nil }
    private var batchResults: [UploadResult] { UploadResult.settled(in: items, admin: account?.role == "admin") }

    private func resultTitle(_ result: UploadResult) -> String {
        let prefix = result.number.map { "第 \($0) 批 · " } ?? ""
        if !result.failedIDs.isEmpty { return prefix + "上传结束，\(result.failedIDs.count) 项失败" }
        if result.completed > 0 { return prefix + "上传完成" }
        return prefix + (result.skipped > 0 ? "本批已处理" : "本批已取消")
    }

    private func resultDetail(_ result: UploadResult) -> String {
        var detail = ["\(result.completed) 项上传成功"]
        if result.administratorsOnly > 0 { detail.append("\(result.administratorsOnly) 项仅管理员可见") }
        if result.skipped > 0 { detail.append("\(result.skipped) 项重复已跳过") }
        if result.cancelled > 0 { detail.append("\(result.cancelled) 项已取消") }
        return detail.joined(separator: " · ")
    }

    private func bytesLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder private var preparationSection: some View {
        let preparingItems = preparing
        let ready = readyItems
        if !preparingItems.isEmpty {
            let waitingForSpace = preparingItems.filter { queue.preparationsWaitingForSpace.contains($0.id) }.count
            let allWaitingForSpace = waitingForSpace == preparingItems.count
            let spaceStatus = "\(waitingForSpace) 项等待存储空间"
            let samples = preparingItems.filter { $0.phase == .preparing }.compactMap { queue.preparations[$0.id] }
            let readyBytes = ready.reduce(Int64(0)) { $0 + $1.size }
            let knownSizes = preparingItems.compactMap(\.sourceByteCount)
            let total = knownSizes.count == preparingItems.count ? readyBytes + knownSizes.reduce(0, +) : nil
            let progress = ByteProgress(processed: samples.reduce(readyBytes) { $0 + $1.bytesRead }, total: total)
            let count = "\(ready.count) / \(ready.count + preparingItems.count) 项就绪"
            let read = "已读取 \(progress.byteCountText)"
            let cloudDownloads = samples.compactMap(\.iCloudFraction)
            let iCloud = cloudDownloads.count > 1 ? "\(cloudDownloads.count) 项从 iCloud 下载" : cloudDownloads.first.map {
                "iCloud 下载 \($0.formatted(.percent.precision(.fractionLength(0))))"
            }
            let summary = iCloud.map { "\(read) · \($0)" } ?? read
            Section {
                Button {
                    withAnimation(reduceMotion ? nil : NativeMotion.spring) { showingPreparationTasks.toggle() }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(allWaitingForSpace ? "原件等待存储空间" : "正在准备原件").font(.subheadline.weight(.semibold))
                            Text(waitingForSpace > 0 && !allWaitingForSpace ? "\(count) · \(spaceStatus)" : count)
                                .font(.caption).foregroundStyle(NativeTheme.secondaryText).monospacedDigit()
                            if !allWaitingForSpace {
                                if let fraction = progress.fraction { ProgressView(value: fraction) }
                                else { ProgressView() }
                            }
                            Group {
                                if allWaitingForSpace {
                                    if !activeTransfers.isEmpty {
                                        Text("已排队的文件会继续上传。腾出空间后会自动准备原件。")
                                    } else if !ready.isEmpty {
                                        Text("先上传已就绪的文件可释放缓存。")
                                    } else {
                                        Text("腾出手机空间后会自动继续准备。")
                                    }
                                }
                                else if iCloud != nil { Text(summary) }
                                else if progress.fraction == 1 { Text("原件已读取，正在校验") }
                                else if waitingForSpace == 0, progress.total != nil, samples.count == 1, let sample = samples.first,
                                        !preparingItems.contains(where: { $0.phase == .waitingForICloud }) {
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
                .accessibilityValue("\(count)，\(waitingForSpace > 0 ? spaceStatus : summary)，\(showingPreparationTasks ? "已展开" : "已收起")")
                .accessibilityHint(showingPreparationTasks ? "收起准备任务列表" : "展开准备任务列表")
                .accessibilityIdentifier("upload-preparation-tasks")
                if showingPreparationTasks {
                    ForEach(preparingItems) { taskRow($0) }
                }
            }
            .listRowBackground(NativeTheme.background)
        }
    }

    private func uploadSummary(active: [UploadItem], preparing: [UploadItem], waitingForSpace: Int,
                               paused: Int, awaitingReview: Int, batch: Set<UUID>, progress: ByteProgress) -> some View {
        let sending = active.filter { $0.phase == .uploading }.count
        let retrying = active.filter { $0.phase == .queued && $0.retry != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("上传进度")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            let waiting = active.count - sending - retrying
            let status = [(sending, "进行中"), (waiting, "排队"), (retrying, "等待自动重试"),
                          (preparing.count - waitingForSpace, "准备原件"), (paused, "已暂停"), (awaitingReview, "待确认原件")]
                .filter { $0.0 > 0 }.map { "\($0.0) 项\($0.1)" }.joined(separator: "，")
            Text(status.isEmpty ? "等待原件就绪" : status)
                .font(.subheadline)
                .foregroundStyle(NativeTheme.secondaryText)
                .monospacedDigit()
            if let name = UploadItem.commonBatchName(in: active) {
                Text("批次：\(name)").font(.subheadline)
            }
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
                    .accessibilityLabel("上传进度")
                    .accessibilityIdentifier("upload-batch-progress")
            }
            let sent = "已发送 \(progress.byteCountText)"
            Text(progress.percentageText.map { "\(sent) · \($0)" } ?? sent).monospacedDigit()
                .font(.caption).foregroundStyle(NativeTheme.secondaryText)
            if sending > 0 {
                let activity = queue.uploadActivity(for: active)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let rate = activity == .transferring ? queue.uploadRate.map { "\(bytesLabel(Int64($0)))/秒" } : nil
                    let estimate = queue.uploadEstimate(for: batch)
                    let stage = rate == nil ? (activity?.rawValue ?? "正在启动上传任务") : nil
                    Text([rate, stage, estimate].compactMap { $0 }.joined(separator: " · "))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(NativeTheme.secondaryText)
            }
            if !active.isEmpty || !preparing.isEmpty {
                Button { queue.pauseUploads() } label: {
                    Label("暂停上传", systemImage: "pause")
                }
                .buttonStyle(UploadTaskActionStyle(emphasized: true))
                .disabled(!session.canEdit)
                .accessibilityHint("暂停这些文件的上传和原件准备")
                .accessibilityIdentifier("upload-pause-queue")
            }
        }
        .padding(.vertical, 8)
    }

    private var uploadActionLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
    }
    @ViewBuilder private var completionBanner: some View {
        ForEach(batchResults) { result in
            let success = result.failedIDs.isEmpty && result.cancelled == 0
            let tint: Color = success ? .green : .orange
            VStack(alignment: .leading, spacing: 10) {
                Label(resultTitle(result), systemImage: success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.title3.bold()).foregroundStyle(tint)
                    .accessibilityAddTraits(.isHeader)
                Text(resultDetail(result)).font(.subheadline)
                if !result.failedIDs.isEmpty {
                    Button("重试本批失败项 · \(result.failedIDs.count) 项") {
                        IOSUploadNotifications.requestPermission()
                        queue.retryInterrupted(ids: result.failedIDs)
                    }.buttonStyle(NativeActionStyle(kind: .secondary)).disabled(!session.canEdit)
                }
                if !result.ids.isEmpty {
                    Button {
                        session.invalidateCachedLists()
                        album = .uploaded(result.ids)
                    } label: {
                        Label((result.number.map { "查看第 \($0) 批" } ?? "查看本次上传") + " · \(result.ids.count) 项",
                              systemImage: "photo.on.rectangle")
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
        Button { Task { await choosePhotos() } } label: {
            Label("选择照片与视频", systemImage: "plus")
        }
        .disabled(!canAdd)
        .accessibilityIdentifier("upload-add-media")
    }

    private func stageCount(_ stage: Stage) -> Int {
        switch stage {
        case .selection: return selections.count
        case .transfers: return transfers.count
        case .history: return finished.count
        }
    }

    private var taskFilters: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Menu {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        Button { showStage(stage) } label: {
                            if stage == currentStage {
                                Label("\(stage.rawValue) \(stageCount(stage))", systemImage: "checkmark")
                            } else {
                                Text("\(stage.rawValue) \(stageCount(stage))")
                            }
                        }
                    }
                } label: {
                    Label("\(currentStage.rawValue) \(stageCount(currentStage))", systemImage: "chevron.up.chevron.down")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(NativeActionStyle(kind: .secondary, compact: true))
            } else {
                HStack(spacing: 14) {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        let selected = currentStage == stage
                        Button { showStage(stage) } label: {
                            HStack(spacing: 4) {
                                Text(stage.rawValue)
                                if stageCount(stage) > 0 {
                                    Text(stageCount(stage), format: .number)
                                        .font(.caption.weight(.medium)).monospacedDigit()
                                }
                            }
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .font(.subheadline.weight(selected ? .bold : .medium))
                            .foregroundStyle(selected ? NativeTheme.accent : NativeTheme.secondaryText)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) { if selected { Capsule().fill(NativeTheme.accent).frame(width: 22, height: 3) } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(stage.rawValue) \(stageCount(stage)) 项")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("upload-stage-\(String(describing: stage))")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private var hasLimitedAccess: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited }

    private var taskMenu: some View {
        Menu {
            if currentStage == .transfers && !transfers.isEmpty {
                Button { restoreSelection(Set(transfers.map(\.id))) } label: {
                    Label("退回 \(transfers.count) 项到待上传", systemImage: "arrow.uturn.backward")
                }
                .disabled(!session.canEdit)
                .accessibilityIdentifier("upload-cancel-queue")
            }
            if currentStage == .selection && account != nil {
                Button { showingBatchSettings = true } label: {
                    Label("批次设置", systemImage: "slider.horizontal.3")
                }
            }
            if hasLimitedAccess {
                Button { presentLimitedPicker() } label: { Label("管理允许访问的照片", systemImage: "photo.on.rectangle") }
            }
            Button { IOSUploadNotifications.openSettings() } label: {
                Label("后台上传通知", systemImage: "bell")
            }
        } label: {
            Label("任务操作", systemImage: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("upload-task-menu")
    }

    @ViewBuilder private var currentStatus: some View {
        if currentStage == .selection {
            if addingCount > 0 {
                ProgressView("正在加入 \(addingCount) 项…")
            } else if openingPicker {
                ProgressView("正在打开系统相册…")
            } else if loadingAccount && account == nil {
                ProgressView("正在读取登录状态…")
            }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(NativeTheme.inputError) }
            if account == nil && !loadingAccount {
                Button("刷新登录状态") { Task { await loadAccount() } }
            }
        }
        if !queue.error.isEmpty { Text(queue.error).font(.footnote).foregroundStyle(NativeTheme.inputError) }
    }

    @ViewBuilder private func interruptionSection(_ phase: UploadPhase) -> some View {
        let tasks = interruptionTasks.filter { $0.phase == phase }
        if !tasks.isEmpty {
            let failed = phase == .failed
            let preparing = currentStage == .selection
            let operation = preparing ? "准备" : "上传"
            let status = failed ? "\(operation)失败" : "\(operation)已暂停"
            let action = failed ? "重试\(operation)" : "继续\(operation)"
            let expanded = expandedInterruptions.contains(phase)
            Section {
                uploadActionLayout {
                    Button {
                        withAnimation(reduceMotion ? nil : NativeMotion.spring) {
                            if expanded { expandedInterruptions.remove(phase) }
                            else { expandedInterruptions.insert(phase) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text("\(status) \(tasks.count) 项").monospacedDigit()
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(failed ? NativeTheme.inputError : .primary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityHint(expanded ? "收起文件列表" : "展开文件列表")
                    Button {
                        if !preparing { IOSUploadNotifications.requestPermission() }
                        if !failed && !preparing { queue.resumePausedUploads() }
                        else { queue.retryInterrupted(ids: Set(tasks.map(\.id))) }
                    } label: {
                        Label(action, systemImage: failed ? "arrow.clockwise" : "play")
                    }
                    .buttonStyle(UploadTaskActionStyle(emphasized: true))
                    .disabled(!session.canEdit)
                    .accessibilityLabel("\(action) \(tasks.count) 项")
                }
                .padding(.vertical, 4)
                .listRowSeparator(.hidden)
                if expanded {
                    ForEach(tasks) { taskRow($0) }
                }
            }
            .listRowBackground(NativeTheme.background)
        }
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

    private var emptySelection: some View {
        let compact = dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
        return VStack(spacing: compact ? 10 : 14) {
            if !compact {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(NativeTheme.accent)
                    .frame(width: 82, height: 82)
                    .background(NativeTheme.accent.opacity(0.08), in: Circle())
                    .accessibilityHidden(true)
            }
            Text("添加到家庭相册").font(.title3.bold()).multilineTextAlignment(.center)
            if compact { emptySelectionButton }
            Text("选好照片后，再确认家人、日期和可见范围。")
                .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                .multilineTextAlignment(.center)
            if !compact { emptySelectionButton }
            if hasLimitedAccess {
                Button("管理允许访问的照片") { presentLimitedPicker() }.frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12).padding(.vertical, compact ? 8 : 44)
        .listRowBackground(NativeTheme.background)
        .listRowSeparator(.hidden)
    }

    private var emptySelectionButton: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Button { Task { await choosePhotos() } } label: {
                    Text("选择照片与视频").lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!canAdd)
                .accessibilityIdentifier("upload-add-media")
            } else {
                addMediaButton
            }
        }
        .buttonStyle(NativeActionStyle(kind: .primary)).padding(.top, 4)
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
                if !uploadCandidates.isEmpty {
                    let count = selectedUploads.count
                    let action = draft.uploadWhilePreparing ? "边准备边上传 \(count) 项" : "上传所选 \(count) 项"
                    Button { requestUpload() } label: {
                        Text(count == 0 ? "请选择要上传的文件" : action)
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
                    Toggle("边准备边上传", isOn: draftBinding.uploadWhilePreparing)
                        .accessibilityIdentifier("upload-while-preparing")
                } footer: {
                    Text("点上传后，本批文件准备好就自动上传。有原件说明的文件需单独确认。")
                }
                .listRowBackground(NativeTheme.surface)
                Section {
                    NativeBatchNameField(session: session, name: draftBinding.name, error: batchNameError)
                    Toggle("设置本批归档日期", isOn: draftBinding.useArchiveDate)
                    if draft.useArchiveDate {
                        DatePicker("归档日期", selection: draftBinding.archiveDate, displayedComponents: .date)
                            .accessibilityIdentifier("upload-archive-date")
                    }
                }
                .listRowBackground(NativeTheme.surface)
                Section {
                    UploadPermissionControls(permissions: draftBinding.permissions)
                } header: {
                    Text("上传权限")
                } footer: {
                    Text(UploadPermissionControls.explanation)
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
            let bytesRead = queue.preparations[item.id]?.bytesRead ?? 0
            return ByteProgress(processed: bytesRead, total: item.sourceByteCount)
        }
        guard item.confirmed, !item.duplicate, item.phase != .cancelled, item.size > 0 else { return nil }
        return ByteProgress(processed: queue.bytesSent(item), total: item.size)
    }

    private func taskRow(_ item: UploadItem) -> some View {
        let size = item.resources.isEmpty ? item.sourceByteCount : item.size
        let progress = taskProgress(item)
        let iCloudFraction = item.phase == .preparing ? queue.preparations[item.id]?.iCloudFraction : nil
        let isActive = item.phase == .preparing || item.phase == .uploading
        let canSelect = !item.confirmed && (item.phase == .ready || (draft.uploadWhilePreparing && item.phase.needsPreparation))
        let isExcluded = canSelect && excluded.contains(item.id)
        let waitingForSpace = queue.preparationsWaitingForSpace.contains(item.id)
        let status: String
        switch item.phase {
        case .selected, .waitingForICloud:
            status = waitingForSpace ? "等待存储空间" : (item.phase == .selected ? "等待准备" : item.phase.label)
        case .preparing: status = iCloudFraction == nil ? "准备中" : "iCloud 下载"
        case .ready: status = item.awaitsOriginalApproval ? "待确认原件" : isExcluded ? "未选入本批" : "待上传"
        case .queued: status = item.retry == nil ? "排队上传" : "等待自动重试"
        case .uploading: status = queue.uploadStatus(for: item)
        case .complete: status = "已上传"
        default: status = item.phase.label
        }
        let statusColor = item.phase == .failed ? NativeTheme.inputError : isActive ? NativeTheme.accent : NativeTheme.secondaryText
        let detail = isActive
            ? (iCloudFraction ?? progress?.fraction)?.formatted(.percent.precision(.fractionLength(0)))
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
                            if item.phase == .failed && !expanded && !item.message.isEmpty {
                                Text(item.message).font(.caption).foregroundStyle(NativeTheme.secondaryText)
                                    .lineLimit(2)
                            }
                            if let progress, isActive || expanded {
                                ProgressView(value: iCloudFraction ?? progress.fraction)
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
                if canSelect {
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
                Text("禁止外链分享").font(.caption).foregroundStyle(.secondary)
            }
            if !item.warning.isEmpty { Text(item.warning).font(.caption).foregroundStyle(.orange) }
            if let progress {
                Text(item.phase == .preparing ? "已读取 \(progress.byteCountText)" : "已发送 \(progress.byteCountText)")
                    .font(.caption)
            }
            if !item.message.isEmpty && item.phase != .uploading {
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
                UploadReplacementButton(item: item, queue: queue)
                    .disabled(!session.canEdit)
                uploadActionLayout {
                    let operation = item.confirmed ? "上传" : "准备"
                    if item.awaitsOriginalApproval {
                        Button("确认上传") {
                            IOSUploadNotifications.requestPermission()
                            queue.approvePreparedUpload(item.id)
                        }
                        .buttonStyle(UploadTaskActionStyle(emphasized: true))
                        .disabled(!session.canEdit)
                    } else if [.paused, .failed].contains(item.phase) {
                        Button(item.phase == .failed ? "重试\(operation)" : "继续\(operation)") {
                            if item.confirmed { IOSUploadNotifications.requestPermission() }
                            queue.resume(item.id)
                        }
                        .buttonStyle(UploadTaskActionStyle(emphasized: true))
                        .disabled(!session.canEdit)
                    } else if item.phase != .ready {
                        Button("暂停\(operation)") { queue.pause(item.id) }
                            .buttonStyle(UploadTaskActionStyle(emphasized: true))
                    }
                    Button {
                        if item.confirmed { restoreSelection([item.id]) }
                        else { queue.cancelSelection(item.id) }
                    } label: {
                        Label(item.confirmed ? "退回待上传" : "取消选择", systemImage: item.confirmed ? "arrow.uturn.backward" : "xmark")
                    }
                    .buttonStyle(UploadTaskActionStyle())
                    .disabled(!session.canEdit)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var taskList: some View {
        List {
            currentStatus.listRowBackground(NativeTheme.background)
            switch currentStage {
            case .selection:
                if selections.isEmpty && addingCount == 0 && !openingPicker {
                    emptySelection
                }
                if !selections.isEmpty && account != nil {
                    Section {
                        NativeInlineProfilePicker(title: "关联人物与宠物", session: session, profiles: profiles,
                            selection: Binding(get: { draft.profileIDs }, set: {
                                selectPeople($0)
                                UISelectionFeedbackGenerator().selectionChanged()
                            }), quickLimit: 8, loading: loadingAccount)
                            .listRowBackground(NativeTheme.surface)
                    }
                }
                preparationSection
                interruptionSection(.failed)
                interruptionSection(.paused)
                if !readyItems.isEmpty {
                    Section {
                        let selectedCount = selectedReadyUploads.count
                        if draft.uploadWhilePreparing && !queue.preparationsWaitingForSpace.isEmpty && selectedCount > 0 {
                            Button("先上传已就绪 \(selectedCount) 项") { requestUpload(readyOnly: true) }
                                .buttonStyle(UploadTaskActionStyle(emphasized: true))
                                .disabled(!canUpload)
                                .accessibilityIdentifier("upload-ready-first")
                        }
                        ForEach(readyItems) { taskRow($0) }
                    } header: {
                        Text("已就绪 \(readyItems.count) 项").monospacedDigit()
                    }
                }
                duplicateButton.listRowBackground(NativeTheme.background)
            case .transfers:
                let active = activeTransfers
                let preparing = preparingTransfers
                let batch = queue.uploadGroup
                let paused = queue.pausedConfirmedUploadIDs.intersection(batch).count
                let awaitingReview = awaitingApproval.filter { batch.contains($0.id) }.count
                let waitingCount = preparing.filter { queue.preparationsWaitingForSpace.contains($0.id) }.count
                if !batch.isEmpty && (!active.isEmpty || !preparing.isEmpty || paused > 0 || awaitingReview > 0) {
                    uploadSummary(active: active, preparing: preparing, waitingForSpace: waitingCount, paused: paused,
                                  awaitingReview: awaitingReview, batch: batch, progress: queue.batchProgress(for: batch).bytes)
                        .listRowBackground(NativeTheme.surface)
                        .listRowSeparator(.hidden)
                }
                if waitingCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(waitingCount) 项原件等待存储空间")
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                        if !active.isEmpty {
                            Text("已排队的文件会继续上传。腾出空间后会自动准备原件。")
                                .font(.caption).foregroundStyle(NativeTheme.secondaryText)
                        } else if !readyItems.isEmpty {
                            Button("查看 \(readyItems.count) 项已就绪文件") {
                                showingPreparationTasks = false
                                showStage(.selection)
                            }
                                .buttonStyle(UploadTaskActionStyle(emphasized: true))
                                .accessibilityIdentifier("upload-space-show-ready")
                        } else {
                            Text(awaitingApproval.isEmpty ? "腾出手机空间后会自动继续准备。" : "下方的原件确认后可先上传。")
                                .font(.caption).foregroundStyle(NativeTheme.secondaryText)
                        }
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(NativeTheme.background)
                }
                interruptionSection(.failed)
                interruptionSection(.paused)
                ForEach(active) { taskRow($0) }
                if !awaitingApproval.isEmpty {
                    Section {
                        ForEach(awaitingApproval) { taskRow($0) }
                    } header: {
                        Text("待确认原件 \(awaitingApproval.count) 项").monospacedDigit()
                    }
                }
                ForEach(preparing) { taskRow($0) }
                completionBanner
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparator(.hidden)
                if transfers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if batchResults.isEmpty {
                            Text("暂无上传任务").font(.headline)
                            Text("在待上传中选好文件并开始上传，就能在这里查看进度。")
                                .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        }
                        Button("前往待上传") { showStage(.selection) }
                            .buttonStyle(NativeActionStyle(kind: .secondary))
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparator(.hidden)
                }
            case .history:
                duplicateButton.listRowBackground(NativeTheme.background)
                if finished.isEmpty {
                    Text("暂无已结束的任务")
                        .foregroundStyle(NativeTheme.secondaryText)
                        .listRowBackground(NativeTheme.background)
                }
                ForEach(finished.reversed()) { taskRow($0) }
                Button("查看家庭时间线") { onTimeline() }
                    .listRowBackground(NativeTheme.background)
                    .listRowSeparator(.hidden)
            }
        }
        .id(listRevision)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await loadAccount() }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                NativePageHeading(title: "上传") {
                    if currentStage == .selection && (!selections.isEmpty || addingCount > 0 || openingPicker) {
                        addMediaButton.labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
                    taskMenu.frame(width: 44, height: 44)
                }
                taskFilters
                taskList
            }
            .toolbar(.hidden, for: .navigationBar)
            .background(NativeTheme.background)
            .tint(NativeTheme.accent)
            .albumDestination($album, session: session)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if currentStage == .selection && account != nil && (draft.useArchiveDate || !selections.isEmpty) {
                    batchActions
                }
            }
            .fullScreenCover(item: $previewItem) { item in
                let active = items.first { $0.id == item.id } ?? item
                UploadTaskPreview(initial: active, items: visibleTasks, queue: queue, session: session)
            }
            .sheet(isPresented: $showingBatchSettings) {
                batchSettings
            }
            .confirmationDialog("删除本机缓存后，上传需重新选择原件", isPresented: Binding(get: { deletingCache != nil }, set: { if !$0 { deletingCache = nil } }), titleVisibility: .visible) {
                if let item = deletingCache { Button("删除缓存", role: .destructive) { queue.cancel(item.id); deletingCache = nil } }
            }
            .sheet(isPresented: $showingDuplicate, onDismiss: {
                if let item = duplicateToLocate {
                    duplicateToLocate = nil
                    album = .archive(item)
                }
            }) {
                UploadDuplicateList(queue: queue, session: session) { item in
                    duplicateToLocate = item
                    showingDuplicate = false
                }
            }
            .onChange(of: batchResults.map(\.id)) { [previous = batchResults.map(\.id)] _ in
                if let result = batchResults.first(where: { !previous.contains($0.id) }) {
                    UIAccessibility.post(notification: .announcement, argument: resultTitle(result))
                }
            }
            .task(id: requestedDay) {
                if let day = requestedDay {
                    var requestedDraft = draft
                    requestedDraft.archiveDate = day
                    requestedDraft.useArchiveDate = true
                    queue.updateBatchDraft(requestedDraft)
                    showStage(.selection)
                    requestedDay = nil
                }
            }
            .task(id: profileRevision) {
                if stage == nil { stage = currentStage }
                queue.configure(session: session)
                if loadedProfileRevision != profileRevision { await loadAccount() }
            }
            .sheet(isPresented: $showPicker) {
                NativePhotoPicker(onFinish: addSelectedMedia)
            }
            .alert("这批影像尚未关联人物或宠物", isPresented: Binding(
                get: { profileConfirmation != nil },
                set: { if !$0 { profileConfirmation = nil } }
            ), presenting: profileConfirmation) { confirmation in
                Button("不关联，直接上传") { startUpload(confirmation.ids, includePreparing: confirmation.includePreparing) }
                Button("返回选择", role: .cancel) { }
            } message: { _ in
                Text("可以在待上传页面直接点选人物或宠物。")
            }
            .alert("部分原件有说明", isPresented: Binding(
                get: { warningConfirmation != nil },
                set: { if !$0 { warningConfirmation = nil } }
            ), presenting: warningConfirmation) { ids in
                Button(draft.profileIDs.isEmpty ? "不关联，继续上传" : "继续上传") {
                    startUpload(ids, includePreparing: false)
                }
                Button("返回检查", role: .cancel) { }
            } message: { _ in
                Text(draft.profileIDs.isEmpty
                    ? "部分文件包含编辑版本或元数据提示。本批尚未关联人物或宠物，可返回待上传页面查看文件或选择档案。"
                    : "部分文件包含编辑版本或元数据提示。可返回任务列表，展开对应文件查看。")
            }
        }
    }

    private func showStage(_ destination: Stage) {
        guard currentStage != destination || stage == nil else { return }
        stage = destination
        expandedTaskID = nil
        expandedInterruptions.removeAll()
        listRevision += 1
    }

    private func restoreSelection(_ ids: Set<UUID>) {
        excluded.subtract(ids)
        queue.restoreSelection(ids)
        showStage(.selection)
    }

    private func addSelectedMedia(_ identifiers: [String], unavailable: Int) {
        showPicker = false
        guard !identifiers.isEmpty || unavailable > 0 else { return }
        message = unavailable > 0 ? "有 \(unavailable) 项无法读取，请调整照片权限后重新选择。" : ""
        showStage(.selection)
        guard let account, !identifiers.isEmpty else { return }
        addingCount = identifiers.count
        listRevision += 1
        Task {
            await queue.add(identifiers: identifiers, account: account)
            addingCount = 0
        }
    }

    private func requestUpload(readyOnly: Bool = false) {
        guard canUpload else { return }
        let includePreparing = draft.uploadWhilePreparing && !readyOnly
        let selected = includePreparing ? selectedUploads : selectedReadyUploads
        guard !selected.isEmpty else { return }
        let ids = Set(selected.map(\.id))
        if !includePreparing, selected.contains(where: { !$0.warning.isEmpty }) { warningConfirmation = ids }
        else { confirmUploadProfiles(ids, includePreparing: includePreparing) }
    }

    private func confirmUploadProfiles(_ ids: Set<UUID>, includePreparing: Bool) {
        if draft.profileIDs.isEmpty {
            profileConfirmation = ProfileConfirmation(ids: ids, includePreparing: includePreparing)
        } else {
            startUpload(ids, includePreparing: includePreparing)
        }
    }

    private func startUpload(_ ids: Set<UUID>, includePreparing: Bool) {
        guard account != nil, batchNameError == nil else { return }
        NativeInputHistory.shared.record(batchName, for: batchNameHistory)
        IOSUploadNotifications.requestPermission()
        queue.confirmDraft(ids: ids, includePreparing: includePreparing)
        showStage(.transfers)
    }

    private func selectPeople(_ ids: Set<Int>) {
        guard let account, account.id == session.account?.id else { return }
        draftBinding.profileIDs.wrappedValue = ids.intersection(Set(profiles.map(\.id)))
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
            queue.refreshBatchProfiles(validIDs: Set(loaded.map(\.id)))
            account = current; profiles = loaded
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
            message = "读取未修改原件需要照片访问权限。请在系统设置中允许「\(AppConfiguration.displayName)」访问所选照片。"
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

private struct UploadReplacementButton: View {
    let item: UploadItem
    let queue: UploadQueue
    @State private var confirming = false

    var body: some View {
        if let mediaID = queue.pendingReplacementTarget(for: item) {
            Button("覆盖旧任务并上传") { confirming = true }
                .buttonStyle(UploadTaskActionStyle(emphasized: true))
                .accessibilityIdentifier("upload-replace-pending")
                .alert("覆盖旧上传任务？", isPresented: $confirming) {
                    Button("取消", role: .cancel) { }
                    Button("覆盖并重新上传", role: .destructive) {
                        IOSUploadNotifications.requestPermission()
                        queue.replacePendingUpload(item.id, mediaID: mediaID)
                    }
                } message: {
                    Text("旧任务已上传的部分会作废。新任务将按本次设置从头上传。")
                }
        }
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
                UploadReplacementButton(item: item, queue: queue)
                    .disabled(!session.canEdit)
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
