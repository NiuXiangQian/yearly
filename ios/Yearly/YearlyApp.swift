import BackgroundTasks
import Combine
import OSLog
import SwiftUI
import UserNotifications

@main
struct YearlyApp: App {
    @UIApplicationDelegateAdaptor(YearlyAppDelegate.self) private var appDelegate
    var body: some Scene { WindowGroup { YearlyRootView(appDelegate: appDelegate) } }
}

@MainActor
final class YearlyAppDelegate: NSObject, UIApplicationDelegate {
    let uploads = UploadQueue(backgroundExecution: IOSUploadBackgroundExecution(), reportBackgroundUpdate: IOSUploadNotifications.post)
    private lazy var continuedUploads = IOSContinuedUploads(queue: uploads)
    private var currentSession: NativeSession?
    private let retryIdentifier = "\(Bundle.main.bundleIdentifier ?? "family.yearly.app").upload-retry"
    private let retryLogger = Logger(subsystem: "family.yearly.app", category: "BackgroundUpload")
    private var scheduledRetry: Date?

    func session(for site: SiteOrigin) -> NativeSession {
        if let currentSession, currentSession.site.url == site.url { return currentSession }
        let session = NativeSession(site: site)
        currentSession = session
        return session
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = BackgroundUploadTransport.shared // Reconnect the stable daemon session on every launch.
        continuedUploads.register()
        if BGTaskScheduler.shared.register(forTaskWithIdentifier: retryIdentifier, using: .main, launchHandler: { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
                self.runUploadRetry(processing)
            }
        }) {
            uploads.scheduleBackgroundRetry = { [weak self] date in self?.scheduleUploadRetry(date) }
        }
        return true
    }

    private func scheduleUploadRetry(_ date: Date?) {
        guard scheduledRetry != date else { return }
        guard let date else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: retryIdentifier)
            scheduledRetry = nil
            return
        }
        let request = BGProcessingTaskRequest(identifier: retryIdentifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = date
        do {
            try BGTaskScheduler.shared.submit(request)
            scheduledRetry = date
        } catch {
            retryLogger.info("Could not schedule upload retry: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func runUploadRetry(_ task: BGProcessingTask) {
        scheduledRetry = nil
        let work = Task { @MainActor in
            let inBackground = UIApplication.shared.applicationState == .background
            if inBackground { uploads.enteredBackground() }
            uploads.setBackgroundRetryExecution(true)
            defer {
                uploads.setBackgroundRetryExecution(false)
                task.expirationHandler = nil
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            await recoverUploads(whileBackgrounded: inBackground)
            while uploads.running && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
        }
        task.expirationHandler = { work.cancel() }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundUploadTransport.identifier else { completionHandler(); return }
        BackgroundUploadTransport.shared.handleEvents { [weak self] in
            Task { @MainActor in
                defer { completionHandler() }
                if application.applicationState == .background { await self?.recoverUploads(whileBackgrounded: true) }
            }
        }
    }

    func recoverUploads(whileBackgrounded: Bool) async {
        let address = UserDefaults.standard.string(forKey: "yearlySite") ?? AppConfiguration.defaultSite
        guard let site = SiteOrigin(address),
              uploads.items.contains(where: { $0.site == site.url.absoluteString && $0.confirmed && $0.phase == .queued }) else { return }
        if whileBackgrounded { uploads.enteredBackground() }
        let session = session(for: site)
        if session.account == nil {
            guard UIApplication.shared.isProtectedDataAvailable else { return }
            await session.restore()
        }
        if currentSession === session {
            uploads.configure(session: session)
            uploads.resumeDeferredWork()
        }
    }
}

@MainActor final class IOSContinuedUploads {
    private static let title = "上传照片与视频"
    private let queue: UploadQueue
    private let identifier = "\(Bundle.main.bundleIdentifier ?? "family.yearly.app").upload"
    private let logger = Logger(subsystem: "family.yearly.app", category: "BackgroundUpload")
    private var observation: AnyCancellable?
    private var estimateTimer: AnyCancellable?
    private var batch: Set<UUID> = []
    private var awaitingTask = false
    private var task: BGTask?
    private var lastProgress: UploadQueue.BatchProgress?
    private var lastSubtitle: String?

    init(queue: UploadQueue) { self.queue = queue }

    func register() {
        guard #available(iOS 26.0, *) else { return }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else { task.setTaskCompleted(success: false); return }
                self.receive(task)
            }
        }
        guard registered else {
            logger.error("Could not register the continued upload task")
            return
        }
        queue.requestContinuedExecution = { [weak self] in self?.request() }
        observation = queue.objectWillChange
            .receive(on: DispatchQueue.main)
            .throttle(for: .milliseconds(450), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
    }

    private func request() {
        guard #available(iOS 26.0, *), UIApplication.shared.applicationState == .active else { return }
        let requested = queue.activeConfirmedUploadIDs
        guard !requested.isEmpty else { return }
        batch.formUnion(requested)
        if task != nil || awaitingTask { refresh(); return }

        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: Self.title,
                                                       subtitle: subtitle(for: queue.batchProgress(for: batch)))
        awaitingTask = true
        do { try BGTaskScheduler.shared.submit(request) }
        catch {
            logger.info("Continued execution unavailable: \(error.localizedDescription, privacy: .public)")
            awaitingTask = false
            batch = []
        }
    }

    private func receive(_ incoming: BGTask) {
        guard #available(iOS 26.0, *), let continued = incoming as? BGContinuedProcessingTask, awaitingTask else {
            incoming.setTaskCompleted(success: false)
            return
        }
        awaitingTask = false
        task = continued
        continued.expirationHandler = { [weak self, weak continued] in
            DispatchQueue.main.async {
                guard let self, let continued, self.task === continued else { return }
                if UIApplication.shared.applicationState == .background { self.queue.enteredBackground() }
                switch self.queue.expireContinuedExecution(for: self.batch) {
                case .handedOff:
                    continued.updateTitle("已转入系统后台上传", subtitle: "可在上传页查看剩余进度")
                    self.logger.notice("Continued upload expired; handed transfer to background URLSession")
                    self.finish(success: true)
                case .saved:
                    continued.updateTitle("上传进度已保存", subtitle: "剩余项目将在获得运行时间后继续")
                    self.logger.notice("Continued upload expired; saved remaining work for automatic recovery")
                    self.finish(success: true)
                case .complete: self.finish(success: true)
                case .interrupted: self.finish(success: false)
                }
            }
        }
        logger.info("Continued upload execution granted")
        queue.setContinuedExecution(true)
        IOSUploadNotifications.cancelStartedReminder()
        estimateTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard !batch.isEmpty else { return }
        let progress = queue.batchProgress(for: batch)
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            if lastProgress != progress {
                lastProgress = progress
                if task.progress.totalUnitCount != progress.totalWork { task.progress.totalUnitCount = progress.totalWork }
                if task.progress.completedUnitCount != progress.completedWork { task.progress.completedUnitCount = progress.completedWork }
            }
            let subtitle = subtitle(for: progress)
            if subtitle != lastSubtitle {
                lastSubtitle = subtitle
                task.updateTitle(Self.title, subtitle: subtitle)
            }
        }
        if !progress.hasActiveUploads { finish(success: progress.succeeded) }
    }

    private func finish(success: Bool) {
        if awaitingTask { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        let completedTask = task
        awaitingTask = false
        task = nil
        batch = []
        lastProgress = nil
        lastSubtitle = nil
        estimateTimer?.cancel()
        estimateTimer = nil
        queue.setContinuedExecution(false)
        completedTask?.expirationHandler = nil
        completedTask?.setTaskCompleted(success: success)
    }

    private func subtitle(for progress: UploadQueue.BatchProgress) -> String {
        if progress.succeeded { return "已完成 \(progress.totalItems) 项" }
        let count = "\(progress.completedItems)/\(progress.totalItems) 项"
        if !progress.hasActiveUploads { return "上传已中断 · \(count)" }
        let sent = ByteCountFormatter.string(fromByteCount: progress.uploadedBytes, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file)
        if progress.remainingBytes == 0 { return "\(count) · \(sent) / \(total)" }
        let remaining = ByteProgress(processed: 0, total: progress.remainingBytes)
        let estimate: String
        if let rate = queue.uploadRate, let seconds = remaining.remainingTime(bytesPerSecond: rate) {
            estimate = "约剩 \(ByteProgress.remainingTimeLabel(seconds))"
        } else {
            estimate = "估算中"
        }
        return "\(estimate) · \(count) · \(sent) / \(total)"
    }
}

@MainActor enum IOSUploadNotifications {
    private static let startedIdentifier = "yearly.upload.started"

    static func requestPermission(openSettingsOtherwise: Bool = false) {
        if #available(iOS 26.0, *), !openSettingsOtherwise { return }
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert])
            } else if openSettingsOtherwise, let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                await UIApplication.shared.open(url)
            }
        }
    }

    static func cancelStartedReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [startedIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [startedIdentifier])
    }

    static func post(_ update: UploadQueue.BackgroundUpdate) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        let identifier: String
        let trigger: UNNotificationTrigger?
        switch update {
        case .started(let count):
            content.title = "后台上传"
            content.body = "正在处理 \(count) 项。可返回上传页查看进度。"
            identifier = startedIdentifier
            // Let the Home Screen transition finish before iOS presents the notification.
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        case .waiting(let count):
            content.title = "上传进度已保存"
            content.body = "\(count) 项等待续传，回到 App 会自动继续。"
            identifier = startedIdentifier
            trigger = nil
        case .finished(let completed, let interrupted):
            content.title = interrupted == 0 ? "后台上传完成" : "有上传任务中断"
            content.body = interrupted == 0 ? "已处理 \(completed) 项。" : "\(interrupted) 项上传中断。可在上传页的「上传任务」中查看并处理。"
            center.removePendingNotificationRequests(withIdentifiers: [startedIdentifier])
            identifier = "yearly.upload.\(UUID().uuidString)"
            trigger = nil
        }
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }
}

@MainActor final class IOSUploadBackgroundExecution: UploadBackgroundExecution {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    func begin(expiration: @escaping @MainActor () -> Void) {
        guard identifier == .invalid else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "保存上传进度与准备下一分片") { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                expiration()
            }
        }
        if identifier == .invalid { expiration() }
    }
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

struct YearlyRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("yearlySite") private var address = AppConfiguration.defaultSite
    @AppStorage("yearlyAppearance") private var appearance: NativeAppearance = .system
    let appDelegate: YearlyAppDelegate
    private var uploads: UploadQueue { appDelegate.uploads }
    @State private var editingSite = false
    @State private var shareSetupError = ""
    var body: some View {
        Group {
            if let site = SiteOrigin(address) {
                NativeAppShell(session: appDelegate.session(for: site), queue: uploads, appearance: $appearance) { editingSite = true }
                    .id(address)
                    .nativeSheet(isPresented: $editingSite) {
                        SiteSettings(address: address, canCancel: true) { newAddress in
                            uploads.pauseAll(); address = newAddress; editingSite = false
                        }
                    }
            } else {
                SiteSettings(address: address, canCancel: false) { address = $0 }
            }
        }
        .background { NativeAppearanceOverride(appearance: appearance).allowsHitTesting(false) }
        .tint(NativeTheme.accent)
        .task(id: address) {
            do { try ShareDestinationStore().save(address) }
            catch { shareSetupError = error.localizedDescription }
        }
        .alert("相册分享设置未更新", isPresented: Binding(get: { !shareSetupError.isEmpty }, set: { if !$0 { shareSetupError = "" } })) {
            Button("知道了", role: .cancel) { shareSetupError = "" }
        } message: { Text(shareSetupError) }
        .onChange(of: scenePhase) { phase in
            if phase == .inactive { uploads.prepareForBackground() }
            if phase == .background { uploads.enteredBackground() }
            if phase == .active {
                IOSUploadNotifications.cancelStartedReminder()
                uploads.enteredForeground()
                Task { await appDelegate.recoverUploads(whileBackgrounded: false) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
            uploads.prepareForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            NativeImageCache.clear()
        }
    }
}

struct NativeAppShell: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var session: NativeSession
    @StateObject private var timeline: NativeTimelineStore
    @Binding var appearance: NativeAppearance
    @AppStorage(MediaTransferRoute.uploadKey) private var uploadRoute: MediaTransferRoute = .defaultRoute
    @AppStorage(MediaTransferRoute.previewKey) private var previewRoute: MediaTransferRoute = .defaultRoute
    let queue: UploadQueue
    let editSite: () -> Void
    @State private var tab = 0
    @State private var timelineTopRequest = 0
    @State private var loggingOut = false
    @State private var showingShares = false
    @State private var uploadDay: Date?
    @State private var profileRevision = 0
    @State private var message = ""
    init(session: NativeSession, queue: UploadQueue, appearance: Binding<NativeAppearance>, editSite: @escaping () -> Void) {
        _session = StateObject(wrappedValue: session)
        _timeline = StateObject(wrappedValue: NativeTimelineStore(session: session))
        _appearance = appearance
        self.queue = queue; self.editSite = editSite
    }

    private var appearanceSettings: some View {
        NavigationLink {
            Form {
                Picker("主题", selection: $appearance) {
                    ForEach(NativeAppearance.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .scrollContentBackground(.hidden)
            .background(NativeTheme.background)
            .navigationTitle("主题")
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                NativeSettingsLabel(title: "主题", symbol: "circle.lefthalf.filled")
                Text(appearance.title).foregroundStyle(NativeTheme.secondaryText)
            }
        }
        .accessibilityLabel("主题")
        .accessibilityValue(appearance.title)
        .accessibilityIdentifier("settings-appearance")
    }

    private func transferSettings(title: String, symbol: String, selection: Binding<MediaTransferRoute>,
                                  oss: String, server: String, footer: String, identifier: String) -> some View {
        let value = selection.wrappedValue == .oss ? oss : server
        return NavigationLink {
            Form {
                Section {
                    Picker(title, selection: selection) {
                        Text(oss).tag(MediaTransferRoute.oss)
                        Text(server).tag(MediaTransferRoute.server)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } footer: {
                    Text(footer).foregroundStyle(NativeTheme.secondaryText)
                }
            }
            .scrollContentBackground(.hidden)
            .background(NativeTheme.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                NativeSettingsLabel(title: title, symbol: symbol, detail: value)
            } else {
                HStack(spacing: 12) {
                    NativeSettingsLabel(title: title, symbol: symbol)
                    Text(value).foregroundStyle(NativeTheme.secondaryText)
                }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    var body: some View {
        Group {
            if session.restoring {
                ProgressView("正在恢复安全登录状态…")
            } else if session.account == nil {
                NativeLoginView(session: session, editSite: editSite)
            } else {
                VStack(spacing: 0) {
                    TabView(selection: $tab) {
                        NativeTimelineView(store: timeline, isActive: tab == 0, topRequest: timelineTopRequest) { day in
                            uploadDay = NativeDay.date(day)
                            tab = 1
                        }
                            .tabItem { Label("时间线", systemImage: "photo.on.rectangle") }.tag(0)
                            .toolbar(.hidden, for: .tabBar)
                        Group {
                            if session.canEdit {
                                NativeUploadView(queue: queue, session: session, profileRevision: profileRevision, requestedDay: $uploadDay) { destination in
                                    session.invalidateCachedLists()
                                    switch destination {
                                    case .timeline:
                                        timeline.focusOnUploads([])
                                    case .batch(let mediaIDs):
                                        timeline.focusOnUploads(mediaIDs)
                                    case .recentUploads:
                                        timeline.showRecentUploads()
                                    case .archive(let item):
                                        timeline.locate(item)
                                    }
                                    tab = 0
                                }
                            } else {
                                NavigationStack { Text("此账号为只读账号，可以浏览家庭回忆。上传需要家庭编辑权限。").padding().navigationTitle("珍藏原片") }
                            }
                        }.tabItem { Label("上传", systemImage: "square.and.arrow.up") }.tag(1)
                            .toolbar(.hidden, for: .tabBar)
                        NativeFamilyView(store: timeline, showTimeline: { profile in
                            timeline.focusOnUploads([])
                            timeline.selected = [profile.id]
                            tab = 0
                        }, onProfileUpdated: { profileRevision += 1 })
                        .tabItem { Label("家人", systemImage: "person.2") }.tag(2)
                            .toolbar(.hidden, for: .tabBar)
                        NavigationStack {
                            Form {
                                Section {
                                    HStack(spacing: 18) {
                                        Text(String((session.account?.displayName ?? "家").prefix(1)))
                                            .font(.system(.title, design: .serif).weight(.semibold))
                                            .foregroundStyle(NativeTheme.accent).frame(width: 64, height: 64)
                                            .background(NativeTheme.background, in: RoundedRectangle(cornerRadius: 16))
                                        VStack(alignment: .leading, spacing: 7) {
                                            Text(session.account?.displayName ?? "家庭成员")
                                                .font(.system(.title2, design: .serif).weight(.semibold))
                                                .accessibilityAddTraits(.isHeader)
                                            HStack(spacing: 8) {
                                                Text(session.account?.roleLabel ?? "只读访客")
                                                    .font(.caption.weight(.semibold)).foregroundStyle(NativeTheme.accent)
                                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                                    .background(NativeTheme.accent.opacity(0.08), in: Capsule())
                                                if let account = session.account {
                                                    Text("ID \(account.id)").font(.caption).foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }.padding(.vertical, 10)
                                }
                                Section("管理与记录") {
                                    NavigationLink { NativeBatchesView(timeline: timeline) } label: {
                                        NativeSettingsLabel(title: "批次查询", symbol: "square.stack")
                                    }
                                    if session.isAdmin {
                                        NavigationLink { NativeOrganizationHomeView(session: session, onUpdated: { Task { await timeline.load(refresh: true) } }) } label: {
                                            NativeSettingsLabel(title: "照片助手", symbol: "sparkles", detail: "整理家人相册 · 自动整理记录")
                                        }
                                        NavigationLink { NativeAccountsView(session: session) } label: {
                                            NativeSettingsLabel(title: "账号管理", symbol: "person.2.badge.gearshape")
                                        }
                                    }
                                    NavigationLink { NativeAuditView(session: session) } label: {
                                        NativeSettingsLabel(title: "修改记录", symbol: "clock.arrow.circlepath")
                                    }
                                    if session.canEdit {
                                        Button { showingShares = true } label: {
                                            HStack {
                                                NativeSettingsLabel(title: "分享管理", symbol: "link")
                                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                            }
                                        }.buttonStyle(.plain)
                                    }
                                }
                                Section("媒体传输") {
                                    transferSettings(title: "上传设置", symbol: "arrow.up.circle", selection: $uploadRoute,
                                                     oss: "直传 OSS", server: "上传到服务器",
                                                     footer: "服务器会将原件存入 OSS，并优先用收到的视频生成预览。切换方式后，已完成的分片会保留。",
                                                     identifier: "settings-upload-route")
                                    transferSettings(title: "预览设置", symbol: "play.rectangle", selection: $previewRoute,
                                                     oss: "从 OSS 加载", server: "从服务器加载",
                                                     footer: "从服务器加载时，首次预览会边传输边缓存。缓存保留期间，再次查看会复用服务器上的文件。",
                                                     identifier: "settings-preview-route")
                                }
                                Section {
                                    appearanceSettings
                                    NavigationLink { NativePasswordView(session: session) } label: {
                                        NativeSettingsLabel(title: "修改密码", symbol: "lock.shield")
                                    }
                                    Button { queue.pauseAll(); editSite() } label: {
                                        HStack {
                                            NativeSettingsLabel(title: "站点与关于", symbol: "globe", detail: session.site.url.host)
                                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                        }
                                    }.buttonStyle(.plain)
                                } header: { Text("安全与设置") }
                                Section {
                                    Button { loggingOut = true } label: {
                                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right").frame(maxWidth: .infinity)
                                    }.buttonStyle(NativeActionStyle(kind: .destructive))
                                }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                            }.scrollContentBackground(.hidden).background(NativeTheme.background)
                                .navigationTitle("账号")
                                .navigationBarTitleDisplayMode(.inline)
                                .confirmationDialog("退出后上传将安全暂停", isPresented: $loggingOut, titleVisibility: .visible) {
                                    Button("退出登录", role: .destructive) {
                                        queue.pauseAll()
                                        Task { do { try await session.logout() } catch { session.error = friendly(error) } }
                                    }
                                }
                        }.tabItem { Label("账号", systemImage: "person.crop.circle") }.tag(3)
                            .toolbar(.hidden, for: .tabBar)
                        if session.isAdmin {
                            NavigationStack {
                                NativeOrganizationHomeView(session: session, onUpdated: { Task { await timeline.load(refresh: true) } })
                            }.tabItem { Label("照片助手", systemImage: "sparkles") }.tag(4)
                                .toolbar(.hidden, for: .tabBar)
                        }
                    }
                    .clipped()
                    NativeLiquidNavigation(selection: $tab, showsMemoryReview: session.isAdmin) { timelineTopRequest += 1 }
                }
                .background(NativeTheme.background)
            }
        }
        .nativeSheet(isPresented: $showingShares) { NativeSharingView(session: session) }
        .task {
            if session.account == nil { await session.restore() }
            queue.configure(session: session)
        }
        .onChange(of: session.account?.id) { _ in
            NativeImageCache.clear()
            queue.configure(session: session)
            showingShares = false
            timeline.resetForAccountChange(); tab = 0
        }
    }
}

struct NativeLoginView: View {
    @ObservedObject var session: NativeSession
    let editSite: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private enum Field { case username, password }
    @FocusState private var focusedField: Field?
    @State private var username = ""
    @State private var password = ""
    @State private var showingVerification = false
    @State private var message = ""

    private var loginName: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        if verticalSizeClass != .compact {
                            Image(decorative: "FamilyAlbumCover")
                                .resizable()
                                .scaledToFill()
                                .frame(height: 132)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        Text("欢迎回家")
                            .font(NativeTheme.display)
                            .accessibilityAddTraits(.isHeader)
                        Text("登录自己的家庭站点，珍藏原片与实况影像。")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                Section("登录家庭账号") {
                    NativeFormField(title: "用户名") {
                        TextField("用户名", text: $username, prompt: NativeTheme.inputPrompt("家庭账户"))
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .username)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .password }
                    }
                    NativeFormField(title: "密码") {
                        SecureField("密码", text: $password, prompt: NativeTheme.inputPrompt("输入密码"))
                            .textContentType(.password)
                            .focused($focusedField, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(openVerification)
                    }
                    Button(action: openVerification) {
                        Text("登录").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NativeActionStyle(kind: .primary))
                    .disabled(showingVerification || loginName.isEmpty || password.isEmpty)
                    if !message.isEmpty { Text(message).foregroundStyle(NativeTheme.inputError).font(.footnote) }
                    if !session.error.isEmpty { Text(session.error).foregroundStyle(.secondary).font(.caption) }
                }
                Section {
                    Text(session.site.url.absoluteString).font(.caption)
                    Button("修改家庭站点地址", action: editSite)
                }
            }
                .scrollContentBackground(.hidden)
                .background(NativeTheme.background)
                .navigationTitle("Yearly")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 6) {
                            Image(decorative: "YearlyMark")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 24, height: 24)
                            Text("Yearly").font(.headline)
                        }
                        .accessibilityAddTraits(.isHeader)
                    }
                }
                .task { focusedField = .username }
                .sheet(isPresented: $showingVerification, onDismiss: {
                    if !message.isEmpty { focusedField = .password }
                }) {
                    NativeLoginVerificationSheet(session: session) { captcha, position in
                        try await session.login(username: loginName, password: password, captcha: captcha, position: position)
                    } onInvalidCredentials: { failure in
                        if failure.status == 401 { password = "" }
                        message = friendly(failure)
                    }
                    .tint(NativeTheme.accent)
                }
        }
    }

    private func openVerification() {
        guard !showingVerification, !loginName.isEmpty, !password.isEmpty else { return }
        focusedField = nil
        message = ""
        showingVerification = true
    }
}

private struct NativeLoginVerificationSheet: View {
    let session: NativeSession
    let login: (LoginCaptcha, Int) async throws -> Void
    let onInvalidCredentials: (NativeAPIError) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var challenge: Challenge = .loading
    @State private var reloadID = 0
    @State private var submitting = false
    @State private var message = ""

    private struct Artwork {
        let captcha: LoginCaptcha
        let backdrop: UIImage
        let card: UIImage
    }

    private enum Challenge {
        case loading
        case ready(Artwork)
        case unavailable
    }

    private var refreshing: Bool {
        if case .loading = challenge { return true }
        return false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("安全验证")
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NativeTheme.secondaryText)
                            .frame(width: 44, height: 44)
                            .background(NativeTheme.background, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭验证")
                    .disabled(submitting)
                }

                switch challenge {
                case .loading:
                    placeholder(loading: true)
                case .ready(let artwork):
                    NativeCaptchaSlider(captcha: artwork.captcha, backdrop: artwork.backdrop, card: artwork.card,
                                        verifying: submitting) { position in
                        submit(artwork.captcha, position: position)
                    }
                    .id(artwork.captcha.id)
                    .disabled(submitting)
                case .unavailable:
                    placeholder(loading: false)
                }

                HStack(alignment: .center, spacing: 12) {
                    if submitting {
                        Text("正在验证…").foregroundStyle(NativeTheme.secondaryText)
                    } else if !message.isEmpty {
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(NativeTheme.inputError)
                    }
                    Spacer(minLength: 0)
                    if case .ready = challenge {
                        Button { reload() } label: {
                            Label("换一张", systemImage: "arrow.clockwise")
                                .fontWeight(.medium)
                                .padding(.horizontal, 3)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(NativeTheme.accent)
                        .disabled(submitting)
                    }
                }
                .font(.footnote)
                .frame(minHeight: 44)
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .background(NativeTheme.surface.ignoresSafeArea())
        .presentationDetents(dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact ? [.large] : [.height(416), .large])
        .interactiveDismissDisabled(submitting)
        .task(id: reloadID) { await load() }
        .onChange(of: message) { value in
            if !value.isEmpty { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private func placeholder(loading: Bool) -> some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 14)
                .fill(NativeTheme.background)
                .aspectRatio(20.0 / 11.0, contentMode: .fit)
                .overlay {
                    if loading { ProgressView("正在加载拼图…").font(.footnote) }
                    else {
                        Button("重新加载拼图") { reload() }
                            .buttonStyle(NativeActionStyle(kind: .secondary))
                    }
                }
            RoundedRectangle(cornerRadius: 14)
                .fill(NativeTheme.background)
                .frame(height: 54)
                .accessibilityHidden(true)
        }
    }

    private func reload(message: String = "") {
        self.message = message
        challenge = .loading
        reloadID += 1
    }

    private func load() async {
        do {
            let captcha = try await session.captcha()
            try Task.checkCancellation()
            guard let backgroundData = captcha.backgroundPNG, let pieceData = captcha.piecePNG,
                  let background = UIImage(data: backgroundData), let piece = UIImage(data: pieceData) else {
                throw UploadFailure(message: "拖动验证加载失败，请重试。")
            }
            challenge = .ready(Artwork(captcha: captcha, backdrop: background, card: piece))
        } catch {
            guard !Task.isCancelled else { return }
            challenge = .unavailable
            message = friendly(error)
        }
    }

    private func submit(_ captcha: LoginCaptcha, position: Int) {
        guard !submitting, !refreshing else { return }
        submitting = true
        message = ""
        Task {
            defer { submitting = false }
            do {
                try await login(captcha, position)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch let failure as NativeAPIError where [401, 422].contains(failure.status) {
                onInvalidCredentials(failure)
                dismiss()
            } catch let failure as NativeAPIError where failure.status == 400 {
                reload(message: "验证未通过，请再试一次。")
            } catch {
                challenge = .unavailable
                message = friendly(error)
            }
        }
    }
}

private struct NativeCaptchaSlider: View {
    let captcha: LoginCaptcha
    let backdrop: UIImage
    let card: UIImage
    let verifying: Bool
    let submit: (Int) -> Void
    @State private var position = 0
    @State private var dragOrigin: Int?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let cardWidth = width * CGFloat(captcha.piece_size) / CGFloat(captcha.width)
                ZStack(alignment: .leading) {
                    Image(uiImage: backdrop).resizable().frame(width: width, height: geometry.size.height)
                    Image(uiImage: card).resizable().frame(width: cardWidth, height: cardWidth)
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
                        .offset(x: (width - cardWidth) * progress)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .aspectRatio(CGFloat(captcha.width) / CGFloat(captcha.height), contentMode: .fit)
            .accessibilityHidden(true)

            GeometryReader { geometry in
                let inset: CGFloat = 3
                let thumbWidth: CGFloat = 50
                let travel = max(0, geometry.size.width - thumbWidth - inset * 2)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 14).fill(NativeTheme.background)
                    Rectangle().fill(NativeTheme.accent.opacity(0.14))
                        .frame(width: inset + (thumbWidth / 2) + travel * progress)
                        .opacity(position == 0 ? 0 : 1)
                    Text("拖动滑块拼合图片")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NativeTheme.secondaryText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .padding(.leading, thumbWidth)
                        .opacity(position == 0 && !verifying ? 1 : 0)
                    Group {
                        if verifying { ProgressView().tint(NativeTheme.onAccent) }
                        else { Image(systemName: "chevron.right").font(.system(size: 19, weight: .semibold)) }
                    }
                        .foregroundStyle(NativeTheme.onAccent)
                        .frame(width: thumbWidth, height: 48)
                        .background(NativeTheme.accent, in: RoundedRectangle(cornerRadius: 11))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("captcha-rail"))
                            .onChanged { drag in
                                guard enabled, travel > 0 else { return }
                                let origin = dragOrigin ?? position
                                dragOrigin = origin
                                position = sliderPosition(from: origin, translation: drag.translation.width, travel: travel)
                            }
                            .onEnded { drag in
                                guard enabled, travel > 0, let origin = dragOrigin else { return }
                                dragOrigin = nil
                                position = sliderPosition(from: origin, translation: drag.translation.width, travel: travel)
                                if position > 0 && position != origin { submit(position) }
                            })
                        .offset(x: inset + travel * progress)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(NativeTheme.line, lineWidth: 1).allowsHitTesting(false) }
                .coordinateSpace(name: "captcha-rail")
            }
            .frame(height: 54)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("验证滑块")
        .accessibilityValue(verifying ? "正在验证" : "\(position / 10)%")
        .accessibilityHint("向上或向下轻扫调整位置，然后使用提交验证操作")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: position = min(1000, position + 15)
            case .decrement: position = max(0, position - 15)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text("提交验证")) {
            if enabled, position > 0 { submit(position) }
        }
    }

    private var progress: CGFloat { CGFloat(position) / 1000 }

    private func sliderPosition(from origin: Int, translation: CGFloat, travel: CGFloat) -> Int {
        let value = CGFloat(origin) + translation * 1000 / travel
        return Int(min(1000, max(0, value)).rounded())
    }
}

struct SiteSettings: View {
    @NativeDismiss private var dismiss
    @State private var draft: String
    private let address: String
    let canCancel: Bool
    let onConnect: (String) -> Void

    init(address: String, canCancel: Bool, onConnect: @escaping (String) -> Void) {
        _draft = State(initialValue: address)
        self.address = address
        self.canCancel = canCancel
        self.onConnect = onConnect
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Image("ShareLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 112, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("Yearly")
                        Text("让成长有迹可循").font(.title2.bold())
                        Text("把照片、实况影像与成长日记，珍藏在自己的家庭站点。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 12)
                }
                Section {
                    NativeFormField(
                        title: "家庭站点 HTTPS 地址",
                        error: !draft.isEmpty && SiteOrigin(draft) == nil
                            ? "请输入有效的 HTTPS 站点地址，并去掉查询参数和页面锚点。" : nil,
                        accessory: { NativeHistoryMenu(key: .siteAddress, label: "站点地址历史", text: $draft) }
                    ) {
                        TextField("", text: $draft, prompt: NativeTheme.inputPrompt("https://example.com/yearly/"))
                            .textContentType(.URL).keyboardType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Button("连接家庭站点") {
                        guard let site = SiteOrigin(draft) else { return }
                        if let previous = SiteOrigin(address), previous.url != site.url {
                            NativeInputHistory.shared.record(previous.url.absoluteString, for: .siteAddress)
                        }
                        NativeInputHistory.shared.record(site.url.absoluteString, for: .siteAddress)
                        onConnect(site.url.absoluteString)
                    }
                    .disabled(SiteOrigin(draft) == nil)
                } header: { Text("家庭站点") } footer: {
                    Text("填写家庭站点 HTTPS 地址，保留安装路径。更换站点会中断当前上传。")
                }
                Section("数据与隐私") {
                    Label("照片仅在你选择并上传后发送至家庭站点配置的存储。", systemImage: "photo.on.rectangle")
                    Label("登录会话和账号密码分开保存在此设备的钥匙串。", systemImage: "lock.shield")
                    if let privacy = AppConfiguration.url(for: "YearlyPrivacyPolicyURL") {
                        Link("隐私政策", destination: privacy)
                    }
                    if let support = AppConfiguration.url(for: "YearlySupportURL") {
                        Link("帮助与支持", destination: support)
                    }
                }.font(.subheadline)
                Section("关于") {
                    LabeledContent("yearly", value: version)
                }
            }
            .navigationTitle(canCancel ? "站点与关于" : "欢迎使用 yearly")
            .toolbar {
                if canCancel {
                    ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                }
            }
        }
    }

    private var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}
