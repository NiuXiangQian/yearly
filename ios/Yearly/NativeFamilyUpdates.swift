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
    @Published private(set) var newestRequest = 0
    func showNewest() {
        newestRequest += 1
        consumeInboxRequest()
    }
    var viewingInbox = false
    func consumeInboxRequest() {
        presentInbox = false
        toast = false
        hideToast?.cancel()
    }
    @Published private(set) var unread = 0
    @Published private(set) var latest = 0
    @Published private(set) var enabled = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var requestingPermission = false
    @Published private(set) var toast = false
    private var scope: String?
    private(set) var revision = 0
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
        enabled = false
        permissionDenied = false
        if account == nil { cancelDelivery() }
    }

    private func wantsAlerts(_ account: String) -> Bool {
        defaults.object(forKey: "family-alerts|" + account) as? Bool ?? true
    }

    func setEnabled(_ value: Bool) async {
        guard let account = scope else { return }
        defaults.set(value, forKey: "family-alerts|" + account)
        await syncPermission(allowPrompt: value)
    }

    // A missing preference opts in. The switch reflects the system's actual permission.
    func syncPermission(allowPrompt: Bool) async {
        guard let account = scope else { return }
        guard wantsAlerts(account) else {
            permissionDenied = false
            cancelDelivery()
            return
        }
        var status = await center.notificationSettings().authorizationStatus
        guard scope == account, wantsAlerts(account) else { return }
        if allowPrompt, !Task.isCancelled, UIApplication.shared.applicationState == .active,
           status == .notDetermined || status == .provisional {
            guard !requestingPermission else { return }
            requestingPermission = true
            defer { requestingPermission = false }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
            guard scope == account, wantsAlerts(account) else { return }
        }
        permissionDenied = status == .denied
        if status == .authorized || status == .provisional || status == .ephemeral {
            enabled = true
            schedule()
        } else {
            cancelDelivery()
        }
    }

    private func cancelDelivery() {
        enabled = false
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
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
            if changed { session.uploadCompleted() }
            if changed && !presentInbox && (background || !viewingInbox) {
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
    var active = true
    var openAlbum: () -> Void = {}
    @ObservedObject var alerts = FamilyAlerts.shared
    @State private var showSettings = false
    @State private var expanded: Set<Int> = []
    @State private var marking: Set<Int> = []
    @State private var pendingRead: Set<Int> = []
    @State private var loaded = false
    @State private var loadedKey = ""
    @State private var groups: [NativeUploadGroup] = []
    @Environment(\.scenePhase) private var phase
    @State private var rows: [NativeTimelineItem] = []
    @State private var cursor: Int?
    @State private var unreadOnly = false
    @State private var loadedThrough = 0
    @State private var selection: NativeTimelineItem?
    @State private var busy = false
    @State private var error = ""
    @State private var confirmRead = false
    @State private var webPushAvailable = false
    @Environment(\.dynamicTypeSize) private var textSize
    private struct PushStatus: Decodable { let available: Bool }
    @State private var generation = 0
    @State private var scrollReset = 0
    @State private var retryPage = false
    @State private var queuedRefresh = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                NativePageHeading(title: "动态") {
                    Button("标为已读") { confirmRead = true }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                        .disabled(busy || !rows.contains { $0.unread == true })
                    Button { showSettings = true } label: {
                        Image(systemName: alerts.enabled ? "bell.badge" : "bell")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("通知设置").accessibilityIdentifier("updates-settings")
                }
                Picker("通知范围", selection: $unreadOnly) {
                    Text("全部动态").tag(false)
                    Text("未读 \(alerts.unread)").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 8)
                if !busy && alerts.latest > loadedThrough && loaded && error.isEmpty {
                    Button("有新上传，点按查看") { alerts.showNewest() }
                        .buttonStyle(NativeActionStyle(kind: .secondary)).padding(.horizontal, 16)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if rows.isEmpty && !busy && error.isEmpty && loaded {
                            emptyState
                        }
                        ForEach(groups) { group in
                            updateGroup(group)
                        }
                        if !error.isEmpty {
                            VStack(spacing: 8) {
                                Text(error).foregroundStyle(NativeTheme.inputError)
                                Button("重新加载") { Task { await load(more: retryPage) } }
                            }.frame(maxWidth: .infinity)
                        } else if busy {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if cursor != nil {
                            Button("查看更早的上传") { Task { await load(more: true) } }
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .onAppear { Task { await load(more: true) } }
                        }
                    }.padding(.top, 10).padding(.bottom, 24)
                }
                .id("\(loadedKey)|\(scrollReset)")
                .refreshable { await load() }
            }
            .toolbar(.hidden, for: .navigationBar)
            .background(NativeTheme.background)
            .confirmationDialog("标记当前列表中的未读动态？", isPresented: $confirmRead, titleVisibility: .visible) {
                Button("将这 \(rows.filter { $0.unread == true }.count) 项标为已读") { Task { await read(rows) } }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showSettings) { alertSettings }
            .task(id: "\(store.session.cacheScope ?? "")|\(unreadOnly)") {
                let key = "\(store.session.cacheScope ?? "")|\(unreadOnly)"
                if key != loadedKey {
                    rows = []; groups = []; cursor = nil; loaded = false; expanded.removeAll()
                    loadedKey = key
                }
                if !loaded || alerts.latest > loadedThrough { await load() }
            }
            .onChange(of: alerts.newestRequest) { _ in
                if selection == nil { showNewest() } else { queuedRefresh = true }
            }
            .onChange(of: active) { nowActive in
                if nowActive && !busy && (alerts.latest > loadedThrough || !loaded) {
                    scrollReset += 1
                    Task { await load() }
                }
            }
            .onChange(of: phase) { phase in
                if phase == .active && active && selection == nil && !busy { Task { await alerts.refresh(store.session) } }
            }
            .fullScreenCover(item: $selection, onDismiss: {
                if unreadOnly { rows.removeAll { $0.unread != true } }
                regroup()
                if queuedRefresh { showNewest() }
            }) { item in
                NativeMediaCollection(session: store.session, initial: item, items: rows, profiles: store.profiles,
                    onSaved: { Task { await load() } },
                    onDeleted: { deleted in rows.removeAll { $0.id == deleted.id }; regroup() },
                    onViewed: { current in
                        Task { await read([current]) }
                        if !busy, cursor != nil, rows.suffix(5).contains(where: { $0.id == current.id }) {
                            Task { await load(more: true) }
                        }
                    })
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: unreadOnly ? "checkmark.circle" : "photo.stack")
                .font(.system(size: 38, weight: .light)).foregroundStyle(NativeTheme.accent)
            Text(unreadOnly ? "动态都看完了" : "还没有新动态").font(.title3.bold())
            Text(unreadOnly ? "可以在全部动态里再看一次。" : "家人新上传的照片和视频会出现在这里。")
                .font(.subheadline).foregroundStyle(NativeTheme.secondaryText).multilineTextAlignment(.center)
            if unreadOnly { Button("查看全部动态") { unreadOnly = false }.frame(minHeight: 44) }
            else {
                Button(alerts.enabled ? "查看相册" : "设置上传提醒") {
                    if alerts.enabled { openAlbum() } else { showSettings = true }
                }.buttonStyle(NativeActionStyle(kind: .secondary))
            }
        }.padding(.horizontal, 24).frame(maxWidth: .infinity).padding(.top, 74)
    }

    @ViewBuilder private func updateGroup(_ group: NativeUploadGroup) -> some View {
        if let first = group.items.first {
            let owner = first.owner_name ?? "家人"
            let opened = expanded.contains(group.id)
            let limit = textSize.isAccessibilitySize ? 4 : 9
            let visible = opened ? group.items : Array(group.items.prefix(limit))
            VStack(alignment: .leading, spacing: 9) {
                let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(owner + " 上传了 \(group.items.count) 项").font(.headline)
                        HStack(spacing: 6) {
                            if let date = first.uploadDate {
                                Text(date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))
                            }
                            if let name = first.batch_name, !name.isEmpty { Text("· " + name).lineLimit(1) }
                        }.font(.caption).foregroundStyle(NativeTheme.secondaryText)
                    }
                    if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if group.unread > 0 {
                        Button("看未读 \(group.unread)") { selection = group.items.first { $0.unread == true } }
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 14)
                LazyVGrid(columns: NativeAlbumPhoto.columns(for: textSize), alignment: .leading, spacing: 3) {
                    ForEach(visible) { row in
                        Button { selection = row } label: {
                            NativeAlbumPhoto(session: store.session, item: row, file: row.primary)
                                .overlay(alignment: .topTrailing) {
                                    if row.unread == true {
                                        Circle().fill(NativeTheme.accent).frame(width: 11, height: 11)
                                            .overlay(Circle().stroke(.white, lineWidth: 2)).padding(7)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(owner + "，" + row.label + "，归档于" + row.day)
                        .accessibilityValue(row.unread == true ? "未读" : "已读")
                        .accessibilityIdentifier("updates-item-\(row.id)")
                    }
                }
                if group.items.count > limit {
                    Button(opened ? "收起" : "展开其余 \(group.items.count - limit) 项") {
                        if opened { expanded.remove(group.id) } else { expanded.insert(group.id) }
                    }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                }
            }.padding(.horizontal, 5)
        }
    }

    private var alertSettings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("系统通知", isOn: Binding(get: { alerts.enabled }, set: { value in
                        Task { await alerts.setEnabled(value) }
                    })).disabled(alerts.requestingPermission)
                    if alerts.enabled && UIApplication.shared.backgroundRefreshStatus != .available {
                        Text("后台刷新未开启，打开相册后会检查新上传。").foregroundStyle(.secondary)
                    }
                    if alerts.permissionDenied {
                        Link("在系统设置中允许通知", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                } footer: {
                    Text("家人上传后会在动态里提醒你。系统通知依赖 iOS 后台刷新，可能延迟。")
                }
                if webPushAvailable {
                    Section {
                        Text("用 Safari 打开家庭站点，选择分享菜单里的“添加到主屏幕”。从新图标登录，进入铃铛的通知设置，开启此设备的网页推送。")
                        Link("打开家庭站点", destination: store.session.site.url.appendingPathComponent("family"))
                    } header: { Text("网页推送") } footer: {
                        Text("选一种提醒方式即可，避免重复通知。")
                    }
                }
            }.navigationTitle("通知设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showSettings = false } } }
            .task {
                let status: PushStatus? = try? await store.session.get("/family/push", refresh: true)
                webPushAvailable = status?.available == true
            }
        }
    }

    private func showNewest() {
        queuedRefresh = false
        scrollReset += 1
        if unreadOnly { unreadOnly = false }
        else { Task { await load() } }
    }

    private func regroup() {
        groups = NativeUploadGroup.grouped(rows)
    }

    private func load(more: Bool = false) async {
        if more && (cursor == nil || busy) { return }
        generation += 1
        let ticket = generation, scope = store.session.cacheScope, revision = alerts.revision
        busy = true; error = ""
        defer { if ticket == generation { busy = false } }
        do {
            var path = "/family/updates?unread_only=\(unreadOnly)"
            if more, let cursor { path += "&before=\(cursor)" }
            let page: Page = try await store.session.get(path, refresh: true)
            guard ticket == generation, scope == store.session.cacheScope, !Task.isCancelled else { return }
            if !more {
                if page.latest_id > alerts.latest { store.session.uploadCompleted() }
                loadedThrough = page.latest_id
            }
            // Swiping through several photos can finish a read while a page is still in flight.
            let alreadyRead = Set(rows.compactMap { $0.unread == false ? $0.notice_id : nil })
            var incoming = page.items
            for index in incoming.indices where alreadyRead.contains(incoming[index].notice_id ?? -1) {
                incoming[index].unread = false
            }
            rows = more ? rows + incoming : incoming
            if unreadOnly && selection == nil { rows.removeAll { $0.unread != true } }
            loaded = true
            regroup()
            cursor = page.next_cursor
            if revision == alerts.revision {
                alerts.update(.init(unread: page.unread, latest_id: page.latest_id), scope: scope)
            } else {
                await alerts.refresh(store.session)
            }
        } catch {
            if ticket == generation, !Task.isCancelled {
                retryPage = more
                self.error = friendly(error)
            }
        }
    }

    private func read(_ selected: [NativeTimelineItem]) async {
        let ids = selected.filter { $0.unread == true }.compactMap(\.notice_id)
        pendingRead.formUnion(ids.filter { !marking.contains($0) })
        guard marking.isEmpty, !pendingRead.isEmpty else { return }
        let scope = store.session.cacheScope
        while !pendingRead.isEmpty, scope == store.session.cacheScope {
            let chunk = Array(pendingRead.prefix(200))
            marking = Set(chunk)
            pendingRead.subtract(marking)
            do {
                let result: NativeInboxSummary = try await store.session.personal("/family/updates/read", json: ["ids": chunk])
                guard scope == store.session.cacheScope else { return }
                alerts.update(result, scope: scope)
                for i in rows.indices where marking.contains(rows[i].notice_id ?? -1) { rows[i].unread = false }
                if selection == nil {
                    if unreadOnly { rows.removeAll { $0.unread != true } }
                    regroup()
                }
            } catch {
                if scope == store.session.cacheScope { self.error = friendly(error) }
            }
            marking.removeAll()
        }
    }
}

struct NativeFamilyAlertBar: View {
    @ObservedObject private var alerts = FamilyAlerts.shared

    var body: some View {
        if alerts.toast && !alerts.presentInbox && alerts.unread > 0 {
            HStack(spacing: 4) {
                Button { alerts.presentInbox = true } label: {
                    Label("家人有 \(alerts.unread) 项新上传，点按查看", systemImage: "bell.fill")
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .padding(.leading, 18)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }
                Button { alerts.consumeInboxRequest() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.medium))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("收起这次提醒")
                .padding(.trailing, 4)
            }
            .buttonStyle(.plain)
            .foregroundStyle(NativeTheme.onAccent)
            .background(NativeTheme.accent)
        }
    }
}

struct FamilyAlertHost: ViewModifier {
    @ObservedObject var session: NativeSession
    @Binding var tab: NativeAppTab
    @ObservedObject private var alerts = FamilyAlerts.shared
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .onChange(of: alerts.presentInbox) { _ in routeNotification() }
            .onChange(of: tab) { newTab in
                alerts.viewingInbox = newTab == .updates
                if newTab == .updates { alerts.consumeInboxRequest() }
            }
            .task(id: "\(session.cacheScope ?? "")|\(phase == .active)") {
                let scope = session.cacheScope
                alerts.bind(scope)
                guard scope != nil, phase == .active else { return }
                routeNotification()
                await alerts.syncPermission(allowPrompt: true)
                while !Task.isCancelled, scope == session.cacheScope {
                    await alerts.refresh(session)
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }

    private func routeNotification() {
        guard alerts.presentInbox, session.account != nil else { return }
        tab = .updates
        alerts.showNewest()
    }
}
