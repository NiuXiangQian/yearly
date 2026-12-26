import BackgroundTasks
import SwiftUI
import UserNotifications

struct NativeInboxSummary: Decodable {
    let unread: Int
    let latest_id: Int
}

@MainActor
final class FamilyAlerts: ObservableObject {
    static let shared = FamilyAlerts()
    nonisolated static let identifier = "yearly.family.upload"
    static let refreshID = (Bundle.main.bundleIdentifier ?? "family.yearly.app") + ".family-refresh"
    @Published var presentInbox = false
    @Published private(set) var unread = 0
    @Published private(set) var latest = 0
    @Published private(set) var enabled = false
    @Published private(set) var toast = false
    private var scope: String?
    private var revision = 0
    private var hideToast: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()

    func bind(_ account: String?) {
        guard account != scope else { return }
        if scope != nil {
            presentInbox = false
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        }
        revision += 1
        scope = account
        unread = 0
        latest = 0
        toast = false
        enabled = account.map { defaults.bool(forKey: "family-alerts|" + $0) } ?? false
        if enabled { schedule() }
        else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID) }
    }

    func setEnabled(_ value: Bool) async -> Bool {
        guard let account = scope else { return false }
        if value {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
                  account == scope else { return false }
        }
        enabled = value
        defaults.set(value, forKey: "family-alerts|" + account)
        if value { schedule() }
        else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        }
        return true
    }

    func schedule() {
        guard enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func update(_ result: NativeInboxSummary, scope account: String?) {
        guard let account, account == scope else { return }
        revision += 1
        unread = result.unread
        latest = result.latest_id
        if unread == 0 {
            toast = false
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
        }
        defaults.set(result.latest_id, forKey: "family-last|" + account)
    }

    @discardableResult func refresh(_ session: NativeSession, background: Bool = false) async -> Bool {
        guard let account = session.cacheScope else { return false }
        bind(account)
        let request = revision
        do {
            let value: NativeInboxSummary = try await session.get("/family/updates/summary", refresh: true)
            guard account == session.cacheScope, account == scope, request == revision, !Task.isCancelled else { return false }
            let key = "family-last|" + account
            let previous = defaults.integer(forKey: key)
            let changed = value.latest_id > previous && value.unread > 0
            update(value, scope: account)
            if changed && !presentInbox {
                if background && enabled {
                    let content = UNMutableNotificationContent()
                    content.title = "家庭相册有新上传"
                    content.body = "家人有新上传，点按查看。"
                    content.sound = .default
                    content.threadIdentifier = Self.identifier
                    try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
                } else if !background {
                    toast = true
                    hideToast?.cancel()
                    hideToast = Task {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled { toast = false }
                    }
                }
            }
            return true
        } catch { return false }
    }
}

struct NativeFamilyInbox: View {
    struct Page: Decodable {
        var items: [NativeTimelineItem]
        let next_cursor: Int?
        let unread: Int
        let latest_id: Int
    }
    @ObservedObject var store: NativeTimelineStore
    var returnToTimeline: () -> Void = {}
    @ObservedObject var alerts = FamilyAlerts.shared
    @NativeDismiss private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var rows: [NativeTimelineItem] = []
    @State private var cursor: Int?
    @State private var unreadOnly = false
    @State private var loadedThrough = 0
    @State private var selection: NativeTimelineItem?
    @State private var busy = false
    @State private var error = ""
    @State private var permissionDenied = false
    @State private var confirmRead = false
    @State private var changingPermission = false
    @State private var webPushAvailable = false
    @Environment(\.dynamicTypeSize) private var textSize
    private struct PushStatus: Decodable { let available: Bool }
    @State private var generation = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("系统通知", isOn: Binding(get: { alerts.enabled }, set: { value in
                        changingPermission = true
                        Task {
                            permissionDenied = !(await alerts.setEnabled(value))
                            changingPermission = false
                        }
                    })).disabled(changingPermission)
                    if alerts.enabled && UIApplication.shared.backgroundRefreshStatus != .available {
                        Text("后台刷新未开启，打开相册后会检查新上传。").foregroundStyle(.secondary)
                    }
                    if permissionDenied {
                        Link("在系统设置中允许通知", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                    if webPushAvailable {
                        DisclosureGroup("需要更及时的锁屏提醒？") {
                            Text("在 Safari 的分享菜单选择“添加到主屏幕”。从主屏幕打开，登录后开启网页推送。两个入口可单独开关，选一个即可。")
                                .font(.subheadline)
                            Link("打开家庭站点", destination: store.session.site.url.appendingPathComponent("family"))
                        }
                    }
                } footer: {
                    Text("家人上传后会在这里提醒你。系统通知依赖 iOS 后台刷新，可能延迟。")
                }
                Section {
                    Picker("通知范围", selection: $unreadOnly) {
                        Text("全部").tag(false)
                        Text("未读 \(alerts.unread)").tag(true)
                    }.pickerStyle(.segmented)
                    if !error.isEmpty {
                        Text(error).foregroundStyle(.red)
                        Button("重新加载") { Task { await load() } }
                    }
                    if !busy && alerts.latest > loadedThrough && error.isEmpty {
                        Button("有新上传，点按刷新") { Task { await load() } }
                    }
                    if rows.isEmpty && !busy && error.isEmpty && alerts.latest == 0 {
                        Label(unreadOnly ? "没有未读通知" : "暂时没有家人新上传的影像", systemImage: "bell")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rows) { row in
                        Button { selection = row } label: {
                            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                            layout {
                                NativeTimelineThumbnail(session: store.session, item: row, file: row.primary)
                                    .frame(width: 100)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text((row.owner_name ?? "家人") + " 上传了" + (row.media_type == "video" ? "视频" : row.media_type == "live_photo" ? "实况" : "照片"))
                                        .font(.subheadline.weight(.medium))
                                    if let date = row.uploadDate {
                                        Text(date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text("归档 · " + row.day).font(.caption).foregroundStyle(.secondary)
                                }
                                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                                if row.unread == true { Text("未读").font(.caption.bold()).foregroundStyle(NativeTheme.accent).fixedSize() }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if busy { ProgressView() }
                    else if cursor != nil { Button("更早的上传") { Task { await load(more: true) } } }
                }
            }
            .navigationTitle("家人新上传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("标为已读") { confirmRead = true }
                        .disabled(busy || !rows.contains { $0.unread == true })
                }
            }
            .confirmationDialog("标记当前列表中的未读通知？", isPresented: $confirmRead, titleVisibility: .visible) {
                Button("将这 \(rows.filter { $0.unread == true }.count) 项标为已读") { Task { await read(rows) } }
                Button("取消", role: .cancel) {}
            }
            .task {
                let status: PushStatus? = try? await store.session.get("/family/push", refresh: true)
                webPushAvailable = status?.available == true
            }
            .refreshable { await load() }
            .task(id: unreadOnly) { rows = []; cursor = nil; await load() }
            .onChange(of: phase) { phase in if phase == .active { Task { await load() } } }
            .fullScreenCover(item: $selection, onDismiss: {
                if unreadOnly { rows.removeAll { $0.unread != true } }
            }) { item in
                NativeMediaCollection(session: store.session, initial: item, items: rows, profiles: store.profiles,
                    onSaved: { Task { await load() } }, onDeleted: { deleted in rows.removeAll { $0.id == deleted.id } },
                    onLocate: { current in selection = nil; dismiss(); returnToTimeline(); store.locate(current) },
                    onViewed: { current in Task { await read([current]) } })
            }
        }
    }

    private func load(more: Bool = false) async {
        generation += 1
        let ticket = generation, scope = store.session.cacheScope
        busy = true; error = ""
        defer { if ticket == generation { busy = false } }
        do {
            var path = "/family/updates?unread_only=\(unreadOnly)"
            if more, let cursor { path += "&before=\(cursor)" }
            let page: Page = try await store.session.get(path, refresh: true)
            guard ticket == generation, scope == store.session.cacheScope else { return }
            if !more { loadedThrough = page.latest_id }
            rows = more ? rows + page.items : page.items
            cursor = page.next_cursor
            alerts.update(.init(unread: page.unread, latest_id: page.latest_id), scope: scope)
        } catch {
            if ticket == generation, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func read(_ selected: [NativeTimelineItem]) async {
        let ids = selected.filter { $0.unread == true }.compactMap(\.notice_id)
        guard !ids.isEmpty else { return }
        let scope = store.session.cacheScope
        do {
            for offset in stride(from: 0, to: ids.count, by: 200) {
                guard scope == store.session.cacheScope else { return }
                let chunk = Array(ids[offset..<min(ids.count, offset + 200)])
                let result: NativeInboxSummary = try await store.session.personal("/family/updates/read", json: ["ids": chunk])
                alerts.update(result, scope: scope)
                for i in rows.indices where chunk.contains(rows[i].notice_id ?? -1) { rows[i].unread = false }
            }
            if unreadOnly && selection == nil { rows.removeAll { $0.unread != true } }
        } catch { self.error = error.localizedDescription }
    }
}


struct FamilyAlertHost: ViewModifier {
    @ObservedObject var session: NativeSession
    let timeline: NativeTimelineStore
    @Binding var tab: Int
    @ObservedObject private var alerts = FamilyAlerts.shared
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if alerts.toast && !alerts.presentInbox && session.account != nil {
                    Button { alerts.presentInbox = true } label: {
                        Label("家人有 \(alerts.unread) 项新上传，点按查看", systemImage: "bell.fill")
                            .font(.callout.weight(.medium)).padding(12).frame(minHeight: 44)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                    .padding(.top, 8)
                }
            }
            .nativeSheet(isPresented: Binding(get: { session.account != nil && alerts.presentInbox }, set: { alerts.presentInbox = $0 })) {
                NativeFamilyInbox(store: timeline, returnToTimeline: { tab = 0 })
            }
            .task(id: "\(session.cacheScope ?? "")|\(phase == .active)") {
                let scope = session.cacheScope
                alerts.bind(scope)
                guard scope != nil, phase == .active else { return }
                while !Task.isCancelled, scope == session.cacheScope {
                    await alerts.refresh(session)
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

struct NativeFamilyBar: View {
    @ObservedObject var store: NativeTimelineStore
    @ObservedObject private var alerts = FamilyAlerts.shared
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text((store.usesUploadOrder ? "上传记录" : store.hasFilters ? "回忆" : "所有回忆") + " · \(store.total)")
                .foregroundStyle(NativeTheme.secondaryText).monospacedDigit()
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            if !store.usesUploadOrder {
                Button("最近加入") { store.showRecentUploads() }
                    .frame(minHeight: 44).accessibilityIdentifier("timeline-recent")
            }
            Button { alerts.presentInbox = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: alerts.unread == 0 ? "bell" : "bell.fill")
                    if alerts.unread > 0 {
                        Text(alerts.unread > 99 ? "99+" : "\(alerts.unread)").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(NativeTheme.unreadBadge, in: Capsule())
                    }
                }.frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("家人新上传，\(alerts.unread) 项未读").accessibilityIdentifier("timeline-updates")
        }.font(.subheadline.weight(.medium)).buttonStyle(.borderless)
    }
}
