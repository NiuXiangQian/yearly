import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct NativeVideoBadge: View {
    let duration: String?
    var usesLightPalette = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill")
            if let duration {
                Text(duration).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(usesLightPalette ? Color.black : Color.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(usesLightPalette ? NativeTheme.timelineBadgeBackground : Color.black.opacity(0.75), in: Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct NativeMediaImage: View {
    private struct LoadedImage {
        let source: String
        let purpose: String
        let image: UIImage
    }

    @ObservedObject var session: NativeSession
    let mediaID: Int
    let fileID: Int
    var purpose = "thumbnail"
    var inTrash = false
    var background = Color(.secondarySystemBackground)
    var contentMode: ContentMode = .fit
    var showsStatus = true
    var preloadsThumbnail = false
    var showsLoadingPlaceholder = true
    var onDisplayed: (() -> Void)? = nil
    @State private var loaded: LoadedImage?
    @State private var failure: (request: String, message: String)?
    @State private var attempt = 0

    var body: some View {
        let cachePrefix = "\(session.site.url.absoluteString)|\(session.account?.id ?? -1)|\(mediaID)|\(fileID)|"
        let source = "\(cachePrefix)\(purpose)|\(inTrash)"
        let requestedPurpose = preloadsThumbnail ? "thumbnail" : purpose
        let currentAttempt = preloadsThumbnail ? 0 : attempt
        let request = "\(source)|\(requestedPurpose)|\(currentAttempt)"
        let image = loaded?.source == source ? loaded?.image : nil
        let failureMessage = failure?.request == request ? failure?.message : nil
        ZStack {
            image != nil || showsLoadingPlaceholder ? background : .clear
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                    .accessibilityLabel("影像预览")
                    .overlay {
                        if let onDisplayed, !preloadsThumbnail {
                            Color.clear.allowsHitTesting(false).task(id: source) {
                                if !Task.isCancelled { onDisplayed() }
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if showsStatus, let failureMessage {
                            retryPreview(failureMessage).padding(.horizontal, 12)
                                .background(Color.black.opacity(0.72), in: Capsule())
                                .padding(8)
                        }
                    }
            } else if !showsStatus {
                Image(systemName: "photo").font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("影像预览")
            } else if let failureMessage {
                retryPreview(failureMessage)
            } else if showsLoadingPlaceholder {
                ProgressView().accessibilityLabel("正在载入预览")
            }
        }
        .task(id: request, priority: preloadsThumbnail ? .utility : .userInitiated) {
            await load(request: request, source: source, cachePrefix: cachePrefix,
                       requestedPurpose: requestedPurpose, readsCache: !inTrash && currentAttempt == 0)
        }
        .onDisappear {
            loaded = nil
            failure = nil
        }
    }

    private func retryPreview(_ message: String) -> some View {
        VStack(spacing: 0) {
            Image(systemName: "photo.badge.exclamationmark").accessibilityHidden(true)
            Button { attempt += 1 } label: { Text("重试预览").frame(minWidth: 44, minHeight: 44) }
                .accessibilityHint(message)
        }.font(.caption)
    }

    private func load(request: String, source: String, cachePrefix: String, requestedPurpose: String, readsCache: Bool) async {
        guard !Task.isCancelled, failure?.request != request else { return }
        if let loaded, loaded.source == source,
           loaded.purpose == purpose || loaded.purpose == requestedPurpose { return }

        let owner = session.account?.id
        let scope = session.cacheScope
        let cacheKey = cachePrefix + requestedPurpose
        let thumbnailKey = cachePrefix + "thumbnail"
        if readsCache {
            if let cached = NativeImageCache.memoryImage(for: cachePrefix + purpose) {
                loaded = LoadedImage(source: source, purpose: purpose, image: cached)
                return
            }
            if requestedPurpose == "preview", loaded?.source != source,
               let thumbnail = NativeImageCache.memoryImage(for: thumbnailKey) {
                loaded = LoadedImage(source: source, purpose: "thumbnail", image: thumbnail)
            }
            let cached = await NativeImageCache.image(for: cacheKey, scope: scope)
            guard !Task.isCancelled, session.account?.id == owner else { return }
            if let cached {
                loaded = LoadedImage(source: source, purpose: requestedPurpose, image: cached)
                return
            }
            if requestedPurpose == "preview", loaded?.source != source {
                let thumbnail = await NativeImageCache.image(for: thumbnailKey, scope: scope)
                guard !Task.isCancelled, session.account?.id == owner else { return }
                if let thumbnail {
                    loaded = LoadedImage(source: source, purpose: "thumbnail", image: thumbnail)
                }
            }
        }

        do {
            let resource = try await session.previewResource(
                mediaID: mediaID, fileID: fileID, purpose: requestedPurpose, inTrash: inTrash, waitForReady: true
            )
            guard let raw = resource.url, let url = AppConfiguration.httpsURL(raw) else {
                throw UploadFailure(message: "图片预览暂时不可用。")
            }
            let result = try await NativeMediaNetwork.image(url, maximumDimension: requestedPurpose == "thumbnail" ? 512 : 2048)
            try Task.checkCancellation()
            guard session.account?.id == owner else { return }
            if !inTrash { NativeImageCache.insert(result, for: cacheKey, scope: scope) }
            loaded = LoadedImage(source: source, purpose: requestedPurpose, image: result)
        } catch {
            if !Task.isCancelled { failure = (request, friendly(error)) }
        }
    }
}

struct NativeTimelineThumbnail: View {
    static let aspectRatio: CGFloat = 4 / 3
    static let cornerRadius: CGFloat = 14

    let session: NativeSession
    let item: NativeTimelineItem
    let file: NativeMediaFile?
    var showsStatus = false
    var usesLightBadges = false

    var body: some View {
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isVideo = item.media_type == "video"
        let isLive = item.media_type == "live_photo"

        Color.clear
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                if let file {
                    NativeMediaImage(session: session, mediaID: item.id, fileID: file.id, showsStatus: showsStatus)
                        .allowsHitTesting(showsStatus)
                } else {
                    NativeTheme.surface.overlay {
                        Image(systemName: "photo").font(.title2).foregroundStyle(.tertiary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
            .overlay(alignment: .bottom) {
                if !title.isEmpty || isVideo {
                    HStack(spacing: 6) {
                        if !title.isEmpty {
                            Text(title).font(.caption).foregroundStyle(.white).lineLimit(1)
                                .padding(.leading, isLive ? 58 : 0)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Spacer(minLength: 0)
                        }
                        if isVideo {
                            NativeVideoBadge(duration: item.videoDuration, usesLightPalette: usesLightBadges).layoutPriority(1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, isVideo ? 7 : 10)
                    .padding(.top, title.isEmpty ? 0 : 24)
                    .background {
                        if !title.isEmpty {
                            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isLive {
                    Label("LIVE", systemImage: "livephoto").font(.caption2.bold())
                        .foregroundStyle(usesLightBadges ? Color.black : Color.primary)
                        .padding(5)
                        .background(
                            usesLightBadges ? AnyShapeStyle(NativeTheme.timelineBadgeBackground) : AnyShapeStyle(.regularMaterial),
                            in: Capsule()
                        )
                        .padding(7)
                }
            }
            .contentShape(Rectangle())
    }
}

struct NativeTimelineView: View {
    private enum TimelineRow: Identifiable {
        case month(String)
        case day(String)

        var id: String {
            switch self {
            case .month(let month): return "month-\(month)"
            case .day(let day): return "day-\(day)"
            }
        }
    }

    private struct ReadingPosition {
        let query: String
        let firstItem: String
        let rowID: String
        let cardDay: String?
        let screenFrame: CGRect
        let panY: CGFloat?
        var requestedRow: String?
        var settlingCard = false
    }

    @ObservedObject var store: NativeTimelineStore
    let isActive: Bool
    var topRequest = 0
    var source: NativeAlbumRoute?
    @State private var destination: NativeAlbumRoute?
    let appendToDay: (String) -> Void
    @Environment(\.scenePhase) private var timelineScenePhase
    @Environment(\.dynamicTypeSize) private var fontSize
    @State private var showingFilter = false
    @State private var showingAISearch = false
    @State private var showingPhotoMap = false
    @State private var showingOrganization = false
    @State private var showingMemories = false
    @State private var showingAge = false
    @State private var shareRequest: NativeShareRequest?
    @State private var selecting = false
    @State private var chosen: [NativeTimelineItem] = []
    @State private var selectionLimit = false
    @State private var selectedItem: NativeTimelineItem?
    @State private var dragToken = UUID().uuidString
    @State private var showingTrash = false
    @State private var showingBatches = false
    @State private var editingItem: NativeTimelineItem?
    @State private var pendingArchiveLocation: NativeTimelineItem?
    @State private var daySettings: String?
    @State private var batchEdit = false
    @State private var diaryRequest: NativeDiaryRequest?
    @State private var readingPosition: ReadingPosition?
    @State private var currentDay = ""
    @State private var returningToStart = false
    @State private var visibleEndItem: String?
    @State private var collapsedMonths: [String: Bool] = [:]
    @State private var collapseAllMonths = false
    @State private var expandedDays: [String: Bool] = [:]
    @State private var expandAllDays = false
    @State private var collapsingDay: String?
    @State private var viewport = NativeTimelineViewport()
    @State private var refreshing = false
    @State private var paginating = false
    @State private var loadRequest = 0
    @State private var scrollRevision = 0
    private var timelineScroll: UIScrollView? { viewport.scroll }
    private var dayFrames: [String: CGRect] { viewport.layout.days }
    @StateObject private var dateRail = NativeDateRailState()
    @AppStorage("timeline.railOnRight") private var railOnRight = true
    @Environment(\.accessibilityReduceMotion) private var reduceRailMotion
    @State private var scrubOffset: CGFloat = 0
    @State private var railHeld = false
    @State private var scrubDay: String?
    @State private var seekingYearStart = false
    @State private var waitingForDay: String?
    private var dayToReveal: String? {
        guard store.hasLoadedQuery, let day = scrubDay, store.groupedItems[day] != nil,
              !seekingYearStart || yearTarget(day) == day else { return nil }
        return day
    }
    private var timelineList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                timelineContent.coordinateSpace(name: "timeline-content").background(NativeTimelineScrollReader(refresh: refreshTimeline, pullToRefreshEnabled: !store.hasNewer, resolve: { value in
                    viewport.scroll = value
                    restoreReadingPosition(using: proxy)
                    if scrubDay != nil { scrollToDay() }
                    loadMoreIfNeeded()
                }, didScroll: { value in
                    if (value.isDragging || value.isDecelerating) && !railHeld && !selecting && !store.isFocused && !refreshing {
                        // A fling can keep the rail visible, but cannot reopen it after a close.
                        let fastDrag = value.isDragging && abs(value.panGestureRecognizer.velocity(in: value).y) > 780
                        if dateRail.expanded || (fastDrag && railAvailable) {
                            dateRail.scrolled(quickly: fastDrag)
                        }
                    }
                    if value.isDragging && scrubDay != nil {
                        if store.pendingAnchorDay != nil { cancelDateJump() }
                        railHeld = false
                        scrubDay = nil
                    }
                    if value.isDragging, let position = readingPosition, position.settlingCard, position.panY == nil {
                        readingPosition = nil
                    }
                    restoreReadingPosition(using: proxy)
                    updateReadingDay(value)
                    loadMoreIfNeeded()
                }, swipeSelection: swipeSelection))
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: NativeTimelineDayPositions.self,
                                           value: NativeTimelineLayout(height: geometry.size.height, firstItem: store.items.first?.stableID))
                })
            }
                .scrollIndicators(dateRail.expanded && railOnRight ? .hidden : .automatic, axes: .vertical)
                .id("\(scrollRevision)|\(store.displayedAnchorDay ?? "")")
                .onPreferenceChange(NativeTimelineSelectionFrames.self) { viewport.selectionFrames = $0 }
                .onPreferenceChange(NativeTimelineDayPositions.self) { layout in
                    let replacedWindow = viewport.layout.firstItem != layout.firstItem
                    viewport.layout = layout
                    restoreReadingPosition(using: proxy)
                    if replacedWindow, let day = dayToReveal, layout.days[day] == nil {
                        proxy.scrollTo("day-\(day)", anchor: .top)
                    }
                    if scrubDay != nil { scrollToDay() }
                    if let scroll = timelineScroll { updateReadingDay(scroll) }
                    loadMoreIfNeeded()
                }
                .overlay(alignment: .bottom) { pagingStatus }
                .task(id: store.pendingAnchorDay) {
                    waitingForDay = nil
                    guard let day = store.pendingAnchorDay else { return }
                    // Keep quick cached jumps free of flashing progress controls.
                    try? await Task.sleep(nanoseconds: 220_000_000)
                    if !Task.isCancelled && store.pendingAnchorDay == day { waitingForDay = day }
                }
                .overlay { railOverlay }
                .onChange(of: store.filterKey) { _ in
                    dateRail.hide(reset: true)
                    railHeld = false
                    scrubDay = nil
                }
                .onChange(of: railOnRight) { _ in
                    if railAvailable && !dateRail.expanded { dateRail.toggle() }
                }
                .onChange(of: selecting) { active in
                    if active {
                        cancelDateJump()
                        dateRail.hide(reset: true)
                        railHeld = false
                    }
                }
                .onChange(of: isActive) { active in
                    if !active { dateRail.hide(reset: true); railHeld = false }
                }
                .onChange(of: timelineScenePhase) { phase in
                    if phase != .active { dateRail.hide(reset: true); railHeld = false }
                }
                .onChange(of: topRequest) { _ in
                    dateRail.hide(reset: true)
                    if destination != nil || showingPhotoMap || showingAISearch || showingOrganization {
                        showingOrganization = false
                        destination = nil
                        showingPhotoMap = false
                        showingAISearch = false
                        return
                    }
                    scrubDay = nil
                    readingPosition = nil
                    railHeld = false
                    if store.anchorDay != nil {
                        returningToStart = true
                        store.focusOnUploads([])
                    } else {
                        proxy.scrollTo("timeline-start", anchor: .top)
                        if let scroll = timelineScroll {
                            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
                        }
                        currentDay = store.items.first.map(store.groupDay) ?? ""
                    }
                }
                .onChange(of: dayToReveal) { day in
                    if let day, viewport.layout.firstItem == store.items.first?.stableID, dayFrames[day] == nil {
                        proxy.scrollTo("day-\(day)", anchor: .top)
                    }
                }
                .onChange(of: collapsingDay) { day in
                    guard let day else { return }
                    proxy.scrollTo("day-\(day)", anchor: .top)
                    collapsingDay = nil
                }
                .onChange(of: store.queryKey) { _ in
                    readingPosition = nil
                    viewport.cardAnchorDay = nil
                }
                .task(id: readingPosition?.settlingCard) {
                    guard readingPosition?.settlingCard == true else { return }
                    // The inner grid can finish laying out after the outer day has been positioned.
                    try? await Task.sleep(nanoseconds: 160_000_000)
                    guard !Task.isCancelled else { return }
                    restoreReadingPosition(using: proxy)
                    readingPosition = nil
                    if let scroll = timelineScroll { updateReadingDay(scroll) }
                    loadMoreIfNeeded()
                }
                .onChange(of: store.loading) { _ in finishLoading() }
        }
    }

    private var timelineContent: some View {
        let groups = store.groupedItems
        let days = store.orderedDays(groups.keys)
        let months = Dictionary(grouping: days) { String($0.prefix(7)) }
        let rows: [TimelineRow] = store.orderedDays(months.keys).flatMap { month in
            var rows: [TimelineRow] = showMonths && !store.showingUploads ? [.month(month)] : []
            if !monthIsCollapsed(month) {
                rows += (months[month] ?? []).map(TimelineRow.day)
            }
            return rows
        }
        return LazyVStack(alignment: .leading, spacing: 8) {
            if store.showingUploads {
                Text("本次上传成功的 \(store.items.count) 项，按归档日期排列")
                    .font(.subheadline).foregroundStyle(NativeTheme.secondaryText).padding(.horizontal, 15)
            } else if store.anchorMediaID != nil {
                HStack {
                    if source == nil || store.archiveExpanded {
                        Label(store.archiveExpanded ? "完整时间线" : "归档位置", systemImage: "scope").foregroundStyle(.tint)
                    }
                    Spacer()
                    if store.archiveExpanded || store.items.isEmpty {
                        Button("回到最新") { store.focusOnUploads([]) }.font(.subheadline)
                    } else if !store.items.isEmpty {
                        Button("查看完整时间线") { prependNewer(expandingArchive: true) }
                            .font(.subheadline).disabled(store.loading)
                    }
                }.padding(.horizontal, 14).frame(minHeight: 44)
            } else {
                if !store.loading || !store.items.isEmpty {
                    if showRecaps && source == nil && !selecting && !store.hasFilters && !store.usesUploadOrder && store.displayedAnchorDay == nil {
                        NativeRecallLink(store: store, showing: $showingMemories).padding(.horizontal, 14)
                    }
                }
                if let anchorDay = store.displayedAnchorDay {
                    HStack {
                        Text(groups[anchorDay] == nil ? "\(anchorDay) 当天暂无影像" : "已定位到 \(anchorDay)")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("回到起点", action: returnToTimelineStart).font(.caption).frame(minHeight: 44)
                    }
                }
            }
            if store.items.isEmpty && !store.error.isEmpty {
                Label(store.error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red)
                Button("重新加载") { Task { await refreshTimeline() } }
                    .buttonStyle(NativeActionStyle()).disabled(refreshing)
            }
            if store.items.isEmpty && (!store.loading || refreshing) && store.error.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: store.hasFilters ? "line.3.horizontal.decrease.circle" : "photo.on.rectangle.angled")
                        .font(.system(size: 40, weight: .light)).foregroundStyle(NativeTheme.accent)
                    Text(store.favoritesOnly ? "还没有收藏" : store.hasFilters ? "没有符合条件的影像" : "还没有家庭回忆")
                        .font(.headline).multilineTextAlignment(.center)
                    Text(store.favoritesOnly ? "点按照片里的爱心即可收藏，只有你能看到。" : store.showingUploads ? "这批影像已移除或暂时无法查看。" : store.hasFilters ? "试试调整筛选条件。" : store.session.canEdit ? "从上传页添加第一张照片或视频。" : "家人上传的照片会显示在这里。")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 40)
            }
            if store.favoritesOnly {
                let pinned = store.items.filter { $0.is_pinned == true }
                if !pinned.isEmpty { daySection(nil, items: pinned) }
            }
            ForEach(rows) { row in
                switch row {
                case .month(let month):
                    monthHeader(month, days: months[month]?.count ?? 0)
                case .day(let day):
                    daySection(day, items: groups[day] ?? [])
                }
            }
            if let last = store.items.last?.stableID, store.cursor != nil {
                Color.clear.frame(height: 1).accessibilityHidden(true)
                    .onAppear { visibleEndItem = last; loadMoreIfNeeded() }
                    .onDisappear { if visibleEndItem == last { visibleEndItem = nil } }
                    .id("timeline-end-\(last)")
            }
        }.padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 20).id("timeline-start")
    }

    private func cancelDateJump() {
        guard store.pendingAnchorDay != nil else { return }
        scrubDay = nil
        scrubOffset = 0
        if let back = dateRail.previous { currentDay = back.day }
        dateRail.previous = nil
        store.cancelDateJump()
        if let scroll = timelineScroll { updateReadingDay(scroll) }
    }

    @ViewBuilder private var pagingStatus: some View {
        if let day = store.pendingAnchorDay {
            if waitingForDay == day || !store.error.isEmpty { dateJumpStatus(day) }
        } else if !store.items.isEmpty && !store.error.isEmpty {
            VStack(spacing: 8) {
                Label(store.error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.red)
                Button("重新加载") { Task { await refreshTimeline() } }
                    .buttonStyle(NativeActionStyle()).disabled(refreshing)
            }
            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.bottom, 8)
        } else if store.loading && !refreshing {
            ProgressView().padding(8).background(.regularMaterial, in: Circle())
                .padding(.bottom, 8).allowsHitTesting(false)
        }
    }

    private func dateJumpStatus(_ day: String) -> some View {
        VStack(spacing: 4) {
            if !store.error.isEmpty {
                Text("未能定位到 \(day)").font(.subheadline.bold())
                Text(store.error).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if store.error.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("正在定位 \(day)").font(.subheadline)
                } else {
                    Button("重新加载") { loadRequest += 1 }
                        .buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                }
                Button("取消", action: cancelDateJump)
                    .buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                    .accessibilityIdentifier("timeline-rail-cancel")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, store.error.isEmpty ? 2 : 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private func monthIsCollapsed(_ month: String) -> Bool {
        showMonths && !store.showingUploads && !selecting && (collapsedMonths[month] ?? collapseAllMonths)
    }

    private func monthHeader(_ month: String, days: Int) -> some View {
        let closed = monthIsCollapsed(month)
        return Button {
            readingPosition = nil
            collapsedMonths[month] = !closed
        } label: {
            HStack(spacing: 10) {
                Image(systemName: closed ? "chevron.right" : "chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(NativeTheme.accent)
                Text(NativeDay.date(month + "-01").map {
                    $0.formatted(.dateTime.year().month(.wide).locale(Locale(identifier: "zh_CN")))
                } ?? "拍摄时间未知").font(.headline).lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: 4)
                Text("\(days) 天").font(.caption).foregroundStyle(NativeTheme.secondaryText)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle().fill(NativeTheme.line).frame(height: 1).allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain).disabled(selecting)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(closed ? "已收起" : "已展开")
        .accessibilityHint("按月展开或收起回忆")
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: NativeTimelineDayPositions.self,
                                       value: NativeTimelineLayout(rows: [TimelineRow.month(month).id: geometry.frame(in: .named("timeline-content"))]))
            }
        }
    }

    private var railAvailable: Bool {
        !selecting && !store.isFocused && store.railDays.count > 1
    }

    private var railOverlay: some View {
        ZStack(alignment: .bottom) {
            if dateRail.expanded && railAvailable {
                NativeTimelineRail(state: dateRail, scale: store.railScale, current: currentDay,
                                   right: railOnRight, hold: { held in
                    railHeld = held
                    if held {
                        // Stop any remaining momentum, leaving the photo grid still until release.
                        if let scroll = timelineScroll, scroll.isDecelerating {
                            scroll.setContentOffset(scroll.contentOffset, animated: false)
                        }
                    }
                }, select: jumpFromRail)
                .transition(.opacity)
            }
            if let back = dateRail.previous, !railHeld, !selecting, !store.isFocused,
               !store.loading, store.error.isEmpty, scrubDay == nil {
                Button {
                    dateRail.previous = nil
                    seekRailDay(back.day, offset: back.offset)
                } label: {
                    Label("回到刚才", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                        .foregroundStyle(NativeTheme.onAccent).background(NativeTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain).shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                .accessibilityIdentifier("timeline-rail-undo")
                .padding(.bottom, 10)
                .task(id: back.id) {
                    guard !UIAccessibility.isVoiceOverRunning else { return }
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    if !Task.isCancelled, back.id == dateRail.previous?.id { dateRail.previous = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(reduceRailMotion ? nil : .easeOut(duration: 0.16), value: dateRail.expanded)
    }

    private func yearTarget(_ day: String) -> String {
        guard store.hasLoadedQuery else { return day }
        return store.railScale.yearTarget(from: day) { candidate in
            store.groupedItems[candidate]?.allSatisfy { $0.kind == "event" } == true
        }
    }

    private func jumpFromRail(_ requested: String, yearStart: Bool) {
        let day = yearStart ? yearTarget(requested) : requested
        if let scroll = timelineScroll, let frame = dayFrames[currentDay],
           store.railDays.contains(currentDay) {
            let offset = scroll.contentOffset.y + scroll.adjustedContentInset.top - frame.minY
            if currentDay != day || abs(offset) > 2 {
                dateRail.previous = .init(day: currentDay, offset: offset)
            }
        }
        seekRailDay(day, yearStart: yearStart)
    }

    private func seekRailDay(_ day: String, offset: CGFloat = 0, yearStart: Bool = false) {
        guard store.railDays.contains(day) else { return }
        railHeld = false
        scrubOffset = offset
        seekingYearStart = yearStart
        readingPosition = nil
        currentDay = day
        scrubDay = day
        collapsedMonths[String(day.prefix(7))] = false
        if store.hasLoadedQuery && store.groupedItems[day] != nil {
            scrollToDay()
        } else if store.anchorDay != day {
            store.jump(to: day)
        } else if !store.loading && !store.hasLoadedQuery {
            loadRequest += 1
        }
    }

    private func returnToTimelineStart() {
        dateRail.hide(reset: true)
        railHeld = false
        scrubDay = nil
        readingPosition = nil
        if store.anchorDay != nil {
            returningToStart = true
            store.focusOnUploads([])
        } else if let scroll = timelineScroll {
            scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: !reduceRailMotion)
        }
    }

    private func daySection(_ date: String?, items dayItems: [NativeTimelineItem]) -> some View {
        let pinned = date == nil
        let day = date ?? "pinned"
        let expanded = pinned || selecting || store.isFocused || (expandedDays[day] ?? expandAllDays)
        let stacks = NativeCaptureStacks(dayItems, enabled: !pinned && foldShots && !selecting && !store.isFocused && !store.usesUploadOrder,
                                         expanded: unfoldedShots, covers: shotCovers)
        let visibleItems = expanded ? stacks.visible : Array(stacks.visible.prefix(9))
        let columns = NativeAlbumPhoto.columns(for: fontSize)
        let rightRail = dateRail.expanded && railOnRight && railAvailable
        // Only the first day can grow ahead of existing cards when loading a preceding page.
        let trackCards = viewport.cardAnchorDay == day
            || ((store.hasNewer || store.anchorMediaID != nil) && store.items.first.map(store.groupDay) == day)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                if pinned {
                    Label("已置顶", systemImage: "pin.fill").font(.headline).foregroundStyle(NativeTheme.accent)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    NativeAlbumDate(day: day, count: dayItems.count, includeYear: store.year == nil, ages: store.dayAges(day))
                }
                Spacer(minLength: 0)
                if store.showingUploads && NativeDay.date(day) != nil {
                    Button("查看当天全部") { destination = .day(day) }.font(.caption)
                } else if !pinned && !store.usesUploadOrder && store.session.canEdit {
                    Menu {
                        if NativeDay.date(day) != nil {
                            Button("分享当天", systemImage: "square.and.arrow.up") { shareRequest = NativeShareRequest(day: day, scope: store.shareScope()) }
                            if atRoot { Button("上传到当天", systemImage: "plus") { appendToDay(day) } }
                            Button("给当天写日记", systemImage: "book") { diaryRequest = NativeDiaryRequest(day: day) }
                        }
                        Button("选择当天已加载的影像", systemImage: "checkmark.circle") { selectLoadedDay(dayItems) }
                        Button("当天设置", systemImage: "slider.horizontal.3") { daySettings = day }
                    } label: { Image(systemName: "ellipsis").font(.system(size: 19, weight: .medium)).foregroundStyle(.primary).frame(width: 44, height: 44) }
                    .accessibilityLabel("当天操作")
                }
            }
            .frame(minHeight: 44)
            .padding(.leading, dateRail.expanded && !railOnRight ? NativeTimelineRail.width + 6 : 13)
            .padding(.trailing, rightRail ? NativeTimelineRail.width + 4 : 4)

            LazyVGrid(columns: columns, alignment: .leading, spacing: showDetails || showAge ? 11 : 3) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.stableID) { index, item in
                    // Keep badges clear of the rail without moving the photo or its hit target.
                    let badgeInset: CGFloat = rightRail && (index + 1).isMultiple(of: columns.count) ? NativeTimelineRail.width - 6 : 0
                    let canSelect = selecting && isSelectableMedia(item)
                    let selected = canSelect && chosen.contains { $0.id == item.id }
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            if canSelect { toggleSelection(item) }
                            else { selectedItem = item }
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                if let file = item.primary {
                                    NativeAlbumPhoto(session: store.session, item: item, file: file, showsFavorite: !canSelect && !store.favoritesOnly,
                                                     badgeTrailingInset: badgeInset)
                                        .overlay {
                                            if store.anchorMediaID == item.id {
                                                RoundedRectangle(cornerRadius: 4).strokeBorder(NativeTheme.accent, lineWidth: 3)
                                            }
                                        }
                                        .overlay(alignment: .topLeading) {
                                            if store.anchorMediaID == item.id {
                                                Image(systemName: "scope").font(.caption.bold()).foregroundStyle(NativeTheme.onAccent)
                                                    .padding(5).background(NativeTheme.accent, in: Circle()).padding(5)
                                            }
                                        }
                                } else {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("成长日记").font(.caption2).foregroundStyle(.tint)
                                        Text(item.label).font(.headline).lineLimit(2)
                                        Text(item.content ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
                                    .aspectRatio(1, contentMode: .fit)
                                    .background(NativeTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }
                        }.buttonStyle(.plain)
                        .accessibilityLabel((item.kind == "media" && store.anchorMediaID == item.id ? "当前影像，" : "") + item.label)
                        .accessibilityIdentifier("album-item-\(item.stableID)")
                        .accessibilityValue(item.kind == "media" ? item.mediaAccessibilityValue : "")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .disabled(selecting && item.kind != "media")
                        .background {
                            if canSelect {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: NativeTimelineSelectionFrames.self,
                                                           value: [item.id: geometry.frame(in: .named("timeline-content"))])
                                }
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if item.kind == "media" {
                                VStack(alignment: .trailing, spacing: 4) {
                                    if store.session.canEdit, let restriction = item.privacyRestriction {
                                        NativeMediaPrivacyBadge(restriction: restriction, usesLightPalette: true).accessibilityHidden(true)
                                    }
                                    if canSelect {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .font(.title2).foregroundStyle(.tint).padding(7).background(.regularMaterial, in: Circle())
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(7)
                                .padding(.trailing, badgeInset)
                                .allowsHitTesting(false)
                            }
                        }
                        .modifier(MediaReorderGesture(enabled: !pinned && item.editable(by: store.session.account) && !selecting && !store.isFocused && !store.usesUploadOrder && item.kind == "media", token: dragToken, item: item, store: store))
                        .contextMenu {
                            if !selecting && item.editable(by: store.session.account) {
                                Button(item.kind == "event" ? "编辑日记" : "编辑影像", systemImage: "square.and.pencil") { editingItem = item }
                                if item.kind == "media" && !item.sharingLocked {
                                    Button("分享这项影像", systemImage: "square.and.arrow.up") { shareRequest = NativeShareRequest(items: [item]) }
                                }
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if pinned && !selecting {
                                Image(systemName: "pin.fill")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                                    .frame(width: 26, height: 26).background(NativeTheme.accent, in: Circle())
                                    .padding(6).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        if let key = item.capture_stack, let group = stacks.groups[key] {
                            shotActions(item: item, key: key, count: group.count, day: day)
                        }
                        if item.kind == "media" {
                            if showDetails, let title = item.title, !title.isEmpty {
                                Text(title).font(.caption.weight(.medium)).lineLimit(2).padding(.horizontal, 2)
                            }
                            if showDetails, let count = store.visitCount(for: item) {
                                Text("浏览 \(count.formatted()) 次")
                                    .font(.caption).monospacedDigit().foregroundStyle(NativeTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            let ageCaption = item.childAgeCaption
                            if showAge && !ageCaption.isEmpty {
                                Text(verbatim: ageCaption)
                                    .font(.caption).foregroundStyle(NativeTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if showDetails {
                                Label("上传人 · " + (item.owner_name ?? "未记录"), systemImage: "person.crop.circle")
                                    .font(.caption2.weight(.medium)).foregroundStyle(NativeTheme.secondaryText).lineLimit(2)
                                    .accessibilityLabel("上传人，" + (item.owner_name ?? "未记录"))
                            }
                        }
                        if showDetails && store.usesUploadOrder && !selecting {
                            if let date = item.uploadDate {
                                Text("上传于 \(date.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Button { destination = .archive(item) } label: {
                                Label("跳到归档 · \(item.day)", systemImage: "arrow.turn.down.right")
                                    .font(.caption)
                            }.buttonStyle(.borderless)
                        }
                    }
                    .background {
                        if trackCards {
                            GeometryReader { geometry in
                                Color.clear.preference(key: NativeTimelineDayPositions.self,
                                                       value: NativeTimelineLayout(rows: [item.stableID: geometry.frame(in: .named("timeline-content"))]))
                            }
                        }
                    }
                    .id(item.stableID)
                }
            }
            if !pinned && stacks.visible.count > 9 && !selecting && !store.isFocused {
                Button {
                    readingPosition = nil
                    if expanded {
                        expandedDays[day] = false
                        collapsingDay = day
                    } else { expandedDays[day] = true }
                } label: {
                    Label(expanded ? "收起当天影像" : "展开其余 \(stacks.visible.count - 9) 项",
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
        }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: NativeTimelineDayPositions.self,
                                   value: NativeTimelineLayout(days: [day: geometry.frame(in: .named("timeline-content"))]))
        })
    }

    private func refreshTimeline() async {
        guard !refreshing else { return }
        refreshing = true
        dateRail.hide(reset: true)
        defer {
            refreshing = false
            if !Task.isCancelled { finishLoading() }
        }
        scrubDay = nil
        readingPosition = nil
        returningToStart = false
        async let profiles: Void = store.loadProfiles(refresh: true)
        async let uploaders: Void = store.loadUploaders(refresh: true)
        if store.hasLoadedQuery {
            await store.reloadLoadedPages()
        } else {
            await store.load(refresh: true)
        }
        _ = await (profiles, uploaders)
        guard !Task.isCancelled else { return }
        if store.error.isEmpty && store.needsLoad { loadRequest += 1 }
        await store.loadAvailableYears(refresh: store.hasFilters)
    }

    private var scrollLayoutReady: Bool {
        guard let scroll = timelineScroll else { return false }
        let contentHeight = viewport.layout.height
        return contentHeight > 0 && abs(scroll.contentSize.height - contentHeight) < 1
    }

    private func rememberReadingPosition(beforeAdding added: [NativeTimelineItem]) {
        guard !refreshing, scrubDay == nil, let scroll = timelineScroll, let first = store.items.first else { return }
        let visible = readingViewport(of: scroll)
        let boundaryDay = store.groupDay(first)
        let addedCount = added.filter { store.groupDay($0) == boundaryDay }.count
        var candidate: (id: String, frame: CGRect, cardDay: String?)?
        if addedCount > 0,
           let boundaryItems = store.groupedItems[boundaryDay] {
            let visibleCard = boundaryItems.first { item in
                viewport.layout.rows[item.stableID]?.intersects(visible) == true
            }
            if let visibleCard, let frame = viewport.layout.rows[visibleCard.stableID] {
                candidate = (visibleCard.stableID, frame, boundaryDay)
                viewport.cardAnchorDay = boundaryDay
                if boundaryItems.count + addedCount > 9 { expandedDays[boundaryDay] = true }
            }
        }
        if candidate == nil, let day = dayFrames.filter({ $0.value.intersects(visible) }).min(by: { $0.value.minY < $1.value.minY }) {
            candidate = (TimelineRow.day(day.key).id, day.value, nil)
        }
        if candidate == nil, let month = viewport.layout.rows.filter({ $0.key.hasPrefix("month-") && $0.value.intersects(visible) })
            .min(by: { $0.value.minY < $1.value.minY }) {
            candidate = (month.key, month.value, nil)
        }
        guard let candidate else { return }
        readingPosition = ReadingPosition(query: store.queryKey, firstItem: first.stableID, rowID: candidate.id,
                                          cardDay: candidate.cardDay, screenFrame: candidate.frame.offsetBy(dx: 0, dy: -visible.minY),
                                          panY: scroll.isDragging ? scroll.panGestureRecognizer.translation(in: scroll.superview).y : nil)
    }

    private func readingViewport(of scroll: UIScrollView) -> CGRect {
        let insets = scroll.adjustedContentInset
        return CGRect(x: 0, y: scroll.contentOffset.y + insets.top, width: scroll.bounds.width,
                      height: max(0, scroll.bounds.height - insets.top - insets.bottom))
    }

    private func restoreReadingPosition(using proxy: ScrollViewProxy) {
        guard let position = readingPosition, position.query == store.queryKey, scrollLayoutReady, let scroll = timelineScroll,
              viewport.layout.firstItem == store.items.first?.stableID,
              viewport.layout.firstItem != position.firstItem else { return }
        let visible = readingViewport(of: scroll)
        let frame = position.rowID.hasPrefix("day-") ? dayFrames[String(position.rowID.dropFirst(4))]
            : viewport.layout.rows[position.rowID]
        let cardDayVisible = position.cardDay.flatMap { dayFrames[$0] }?.intersects(visible) == true
        if let frame, frame.intersects(visible) {
            if position.cardDay == nil { readingPosition = nil }
            else if !position.settlingCard { readingPosition?.settlingCard = true }
            let movement = position.panY.flatMap { start in
                scroll.isDragging ? scroll.panGestureRecognizer.translation(in: scroll.superview).y - start : nil
            } ?? 0
            setReadingOffset(frame.minY - position.screenFrame.minY - movement - scroll.adjustedContentInset.top, on: scroll)
            return
        }
        // A retained off-screen frame can still be based on estimated row heights.
        let target = position.cardDay.flatMap { cardDayVisible ? nil : TimelineRow.day($0).id } ?? position.rowID
        guard position.requestedRow != position.rowID, position.requestedRow != target else { return }
        readingPosition?.requestedRow = target
        let space = visible.height - position.screenFrame.height
        let anchorY = space == 0 ? 0 : min(1, max(0, position.screenFrame.minY / space))
        proxy.scrollTo(target, anchor: target == position.rowID ? UnitPoint(x: 0.5, y: anchorY) : .top)
    }

    private func updateReadingDay(_ scroll: UIScrollView) {
        guard !railHeld, scrubDay == nil, readingPosition == nil else { return }
        let readingY = scroll.contentOffset.y + scroll.adjustedContentInset.top + 32
        if let frame = dayFrames[currentDay], frame.minY <= readingY && readingY < frame.maxY { return }
        let day = dayFrames.filter { $0.value.minY <= readingY }.max { $0.value.minY < $1.value.minY }?.key
            ?? dayFrames.min { $0.value.minY < $1.value.minY }?.key
        if let day, day != currentDay { currentDay = day }
    }

    private func scrollToDay() {
        guard !refreshing, let scroll = timelineScroll else { return }
        if scroll.isDragging {
            railHeld = false
            scrubDay = nil
            return
        }
        guard scrollLayoutReady, let day = dayToReveal, let frame = dayFrames[day] else { return }
        if !railHeld { scrubDay = nil }
        setReadingOffset(frame.minY + scrubOffset - scroll.adjustedContentInset.top, on: scroll)
    }

    private func setReadingOffset(_ offset: CGFloat, on scroll: UIScrollView) {
        let minimum = -scroll.adjustedContentInset.top
        let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let target = min(maximum, max(minimum, offset))
        if abs(scroll.contentOffset.y - target) > 0.5 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
        }
    }

    private func finishLoading() {
        guard !refreshing, !store.loading, store.error.isEmpty else { return }
        if let day = scrubDay {
            if seekingYearStart {
                let target = yearTarget(day)
                if target != day {
                    seekRailDay(target, yearStart: true)
                    return
                }
            }
            if store.groupedItems[day] == nil {
                if store.anchorDay != day {
                    if !railHeld { store.jump(to: day) }
                    return
                }
                // An upload can disappear after the date index was fetched. Allow paging and undo.
                scrubDay = nil
                scrubOffset = 0
                currentDay = store.items.first.map(store.groupDay) ?? ""
            } else {
                collapsedMonths[String(day.prefix(7))] = false
            }
        } else if returningToStart {
            returningToStart = false
            DispatchQueue.main.async {
                if let scroll = timelineScroll {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
                }
            }
        }
        DispatchQueue.main.async {
            scrollToDay()
            loadMoreIfNeeded()
        }
    }

    private func loadMoreIfNeeded() {
        guard !refreshing, !paginating, scrollLayoutReady, !railHeld, scrubDay == nil, readingPosition == nil,
              !store.loading, store.hasLoadedQuery, store.error.isEmpty, let scroll = timelineScroll else { return }
        let offsetFromTop = scroll.contentOffset.y + scroll.adjustedContentInset.top
        if store.hasNewer && offsetFromTop <= scroll.bounds.height / 2 {
            prependNewer()
        } else if offsetFromTop >= 0 && store.cursor != nil && visibleEndItem == store.items.last?.stableID {
            paginating = true
            Task {
                await store.load(more: true)
                paginating = false
                finishLoading()
            }
        }
    }

    private func prependNewer(expandingArchive: Bool = false) {
        guard !paginating else { return }
        paginating = true
        Task {
            if expandingArchive { await store.expandArchive(onPrepend: rememberReadingPosition) }
            else { await store.loadNewer(onPrepend: rememberReadingPosition) }
            paginating = false
            finishLoading()
        }
    }

    private var typeLabel: String {
        ["photo": "照片", "live_photo": "实况", "video": "视频"][store.mediaType] ?? "类型"
    }
    private var filterSummary: String {
        var labels: [String] = []
        if let year = store.year { labels.append("\(year)年") }
        if !store.batchName.isEmpty { labels.append("批次 \(store.batchName)") }
        if let uploader = store.uploaderID { labels.append(store.uploaders.first { $0.id == uploader }?.displayName ?? "上传人 #\(uploader)") }
        if !store.selected.isEmpty {
            let names = store.profiles.filter { store.selected.contains($0.id) }.map(\.label)
            labels += names.isEmpty ? ["已选人物与宠物"] : names
        }
        if store.selected.count > 1 { labels.append(store.matchAll ? "全部都有" : "任意一位") }
        if !store.mediaType.isEmpty { labels.append(typeLabel) }
        if let restriction = store.restriction { labels.append(restriction.label) }
        if store.useDateRange { labels.append(NativeDay.string(store.startDate) + " 至 " + NativeDay.string(store.endDate)) }
        return labels.joined(separator: " · ")
    }
    private var activeFilters: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(filterSummary).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    .lineLimit(1)
            }
            Button("清空筛选", systemImage: "xmark.circle.fill", action: store.resetFilters)
                .buttonStyle(NativeActionStyle(compact: true))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("timeline-clear-filters")
        }
        .padding(.leading, 19).padding(.trailing, 14).padding(.bottom, 4)
    }
    private var filterButton: some View {
        Button { showingFilter = true } label: {
            Image(systemName: store.hasFilters ? "line.3.horizontal.decrease.circle.fill" : "slider.horizontal.3")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("筛选")
        .accessibilityValue(store.hasFilters ? "\(store.filterCount) 项已选" : "")
        .accessibilityIdentifier("timeline-filters")
    }

    private var sortMenu: some View {
        Menu {
            Picker("日期依据", selection: Binding(get: { store.byUpload }, set: store.setUploadOrder)) {
                Text("按归档日期").tag(false)
                Text("按上传时间").tag(true)
            }
            Picker("时间顺序", selection: $store.ascending) {
                Text("从新到旧").tag(false)
                Text("从旧到新").tag(true)
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityValue((store.byUpload ? "上传日期，" : "归档日期，") + (store.ascending ? "从旧到新" : "从新到旧"))
    }

    @AppStorage("timeline.showDetails") private var showDetails = false
    @AppStorage("timeline.showAge") private var showAge = false
    @AppStorage("timeline.showMonths") private var showMonths = false
    @AppStorage("timeline.recaps") private var showRecaps = false
    @AppStorage("timeline.foldShots") private var foldShots = false
    @State private var unfoldedShots: Set<String> = []
    @State private var shotCovers: [String: Int] = [:]
    private var shotKey: String { "timeline.covers|" + (store.session.cacheScope ?? "") }

    private func shotActions(item: NativeTimelineItem, key: String, count: Int, day: String) -> some View {
        let open = unfoldedShots.contains(key)
        return HStack(spacing: 6) {
            Button {
                if open { unfoldedShots.remove(key) }
                else { unfoldedShots.insert(key); expandedDays[day] = true }
            } label: {
                Label(open ? "收起 \(count) 张" : "叠放 \(count) 张", systemImage: "square.stack.3d.up")
                    .frame(minHeight: 44)
            }
            if open {
                Button("设为封面") {
                    shotCovers[key] = item.id
                    UserDefaults.standard.set(shotCovers, forKey: shotKey)
                    unfoldedShots.remove(key)
                }.disabled(shotCovers[key] == item.id)
            }
        }.font(.caption).buttonStyle(.borderless)
    }

    private var timelineActions: some View {
        Menu {
            Button("往年这周与家庭年册", systemImage: "book") { showingMemories = true }
            Button("按年龄看 · 同龄对比", systemImage: "birthday.cake") { showingAge = true }
            Section("浏览") {
                if !store.isFocused { sortMenu }
                if railAvailable {
                    Button(dateRail.expanded ? "收起日期轴" : "显示日期轴", systemImage: "calendar") {
                        dateRail.toggle()
                    }
                    Menu("日期轴位置", systemImage: railOnRight ? "sidebar.right" : "sidebar.left") {
                        Picker("日期轴位置", selection: $railOnRight) {
                            Text("左侧").tag(false)
                            Text("右侧").tag(true)
                        }
                    }
                    Button(store.ascending ? "回到最早" : "回到最新", systemImage: "arrow.up.to.line") {
                        returnToTimelineStart()
                    }
                }
                Toggle("按月分组", isOn: $showMonths)
                Toggle("在相册顶部显示往年这周", isOn: $showRecaps)
                Toggle("逐张显示年龄", isOn: $showAge)
                Toggle("显示标题、浏览次数和上传人", isOn: $showDetails)
                Toggle("叠放连续快拍", isOn: $foldShots).disabled(selecting || store.isFocused || store.usesUploadOrder)
            }
            Button("刷新时间线", systemImage: "arrow.clockwise") { Task { await refreshTimeline() } }
                .disabled(refreshing)
            Button("批次查询", systemImage: "square.stack") { showingBatches = true }
            if store.session.canEdit {
                Button("创建分享", systemImage: "square.and.arrow.up") { shareRequest = NativeShareRequest(scope: store.shareScope(hasSelection: !chosen.isEmpty)) }
                Button("回收站", systemImage: "trash") { showingTrash = true }
            }
            if !store.showingUploads {
                Button("展开全部回忆", systemImage: "rectangle.expand.vertical") {
                    scrubDay = nil
                    readingPosition = nil
                    collapseAllMonths = false; collapsedMonths = [:]
                    expandAllDays = true; expandedDays = [:]
                }.disabled(selecting)
                Button("收起全部回忆", systemImage: "rectangle.compress.vertical") {
                    scrubDay = nil
                    readingPosition = nil
                    showMonths = true
                    collapseAllMonths = true; collapsedMonths = [:]
                    expandAllDays = false; expandedDays = [:]
                }.disabled(selecting)
            }
        } label: {
            Label("更多时间线操作", systemImage: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
        }
    }

    private var atRoot: Bool { source == nil }

    @ViewBuilder var body: some View {
        if source == nil {
            NavigationStack { content }
        } else {
            content
        }
    }

    private var yearMenu: some View {
        NativeTimelineYearMenu(year: Binding(get: { store.year }, set: store.setYear),
                               availableYears: store.availableYears) {
            Task { await store.loadAvailableYears(refresh: true) }
        }
    }

    private var albumTools: some View {
        HStack(spacing: 0) {
            if !store.isFocused {
                if store.session.isAdmin {
                    Button { showingOrganization = true } label: {
                        Text("整理").font(.subheadline.weight(.semibold))
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(NativeTheme.accent).frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("timeline-organize")
                }
                Button { showingAISearch = true } label: {
                    Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("搜索照片和视频").accessibilityIdentifier("timeline-search")
                filterButton
            }
            timelineActions
        }
        .labelStyle(.iconOnly).font(.system(size: 20, weight: .medium)).foregroundStyle(.primary)
    }

    @ViewBuilder private var selectButton: some View {
        if store.session.canEdit {
            Button(selecting ? "取消" : "选择") { selecting.toggle(); chosen = [] }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("timeline-select")
        }
    }

    private var albumHeader: some View {
        VStack(spacing: 3) {
            let layout = fontSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                HStack(spacing: 12) {
                    Text(selecting ? "已选 \(chosen.count) 项" : "相册")
                        .font(selecting ? .title2.bold() : .largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !selecting && !store.isFocused {
                        yearMenu.font(.subheadline.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(minHeight: 44)
                    }
                    Spacer(minLength: 0)
                }
                if selecting { selectButton }
                else if fontSize.isAccessibilitySize {
                    HStack { albumTools; Spacer(); selectButton.foregroundStyle(NativeTheme.accent) }
                } else { albumTools }
            }
            .padding(.leading, 19).padding(.trailing, 9).padding(.top, 6)
            if !selecting {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        albumShortcuts.fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ScrollView(.horizontal, showsIndicators: false) { albumShortcuts }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !fontSize.isAccessibilitySize { selectButton }
                }
                .padding(.leading, 19).padding(.trailing, 14)
                .padding(.bottom, 4)
                if !store.isFocused && store.hasFilters { activeFilters }
            }
        }
        .background(NativeTheme.background)
    }

    private var albumShortcuts: some View {
        HStack(spacing: 18) {
            Button {
                if store.isFocused { store.focusOnUploads([]) }
                else if store.usesUploadOrder { store.setUploadOrder(false) }
                else if railAvailable { dateRail.toggle() }
                else { returnToTimelineStart() }
            } label: {
                HStack(spacing: 4) {
                    Text(store.isFocused ? "回到相册" : store.usesUploadOrder ? "上传顺序" : "时间线")
                    if railAvailable && !store.usesUploadOrder {
                        Image(systemName: dateRail.expanded ? "calendar.circle.fill" : "calendar")
                            .font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                    }
                }
            }
            .accessibilityIdentifier("timeline-rail-toggle")
            .accessibilityHint(railAvailable && !store.usesUploadOrder ? (dateRail.expanded ? "收起日期轴" : "显示日期轴") : "")
            .font(.body.bold()).foregroundStyle(NativeTheme.accent)
            .accessibilityAddTraits(.isSelected)
            .overlay(alignment: .bottom) { Capsule().fill(NativeTheme.accent).frame(width: 22, height: 3) }
            Button("最近加入") { destination = .recent }.accessibilityIdentifier("timeline-recent")
            Button("收藏") { destination = .favorites }.accessibilityIdentifier("timeline-favorites")
            Button("地图") { showingPhotoMap = true }.accessibilityIdentifier("timeline-photo-map")
        }
        .buttonStyle(NativeAlbumShortcutStyle())
        .font(.body.weight(.medium)).foregroundStyle(NativeTheme.secondaryText)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var content: some View {
        VStack(spacing: 0) {
            if atRoot { albumHeader }
            Group {
                if store.isFocused { timelineList.id(store.queryKey) }
                else { timelineList }
            }
        }
            .background(NativeTheme.background)
            .navigationTitle(source?.title ?? "相册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(atRoot ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                if !atRoot {
                    ToolbarItem(placement: .topBarTrailing) { selectButton }
                    ToolbarItem(placement: .topBarTrailing) {
                        if !selecting { timelineActions }
                    }
                }
            }
            .onChange(of: store.uploadedMediaIDs) { _ in
                selecting = false
                chosen = []
            }
            .onChange(of: store.uploaderID) { _ in selecting = false; chosen = [] }
            .onChange(of: store.selected) { _ in selecting = false; chosen = [] }
            .onChange(of: store.year) { _ in
                selecting = false
                chosen = []
                scrubDay = nil
                returningToStart = true
            }
            .onChange(of: store.byUpload) { _ in selecting = false; chosen = [] }
            .onChange(of: store.anchorMediaID) { _ in
                selecting = false
                chosen = []
            }
            .task(id: shotKey) {
                shotCovers = UserDefaults.standard.dictionary(forKey: shotKey) as? [String: Int] ?? [:]
                unfoldedShots = []
            }
            .task { await store.loadProfiles(); await store.loadUploaders() }
            .task(id: isActive && timelineScenePhase == .active) {
                if isActive && timelineScenePhase == .active { try? await store.session.refreshAccount() }
            }
            .onReceive(store.session.uploadsChanged) { _ in
                guard isActive, !refreshing, !selecting, !store.isFocused, store.anchorDay == nil, !railHeld else { return }
                if let scroll = timelineScroll,
                   scroll.isTracking || scroll.isDecelerating || scroll.contentOffset.y + scroll.adjustedContentInset.top > 24 { return }
                loadRequest += 1
            }
            .task(id: isActive ? "\(store.queryKey)|\(loadRequest)" : nil) {
                guard isActive, store.needsLoad else { return }
                if !store.items.isEmpty && !store.isFocused && store.anchorDay == nil {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
                guard !Task.isCancelled else { return }
                await store.loadIfNeeded()
                if !Task.isCancelled {
                    if let id = store.anchorMediaID,
                       let item = store.items.first(where: { $0.kind == "media" && $0.id == id }) {
                        collapsedMonths[String(item.day.prefix(7))] = false
                    }
                    if store.anchorDay == nil { currentDay = store.railDays.first ?? "" }
                    finishLoading()
                    await store.loadAvailableYears()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("已选 \(chosen.count) / \(NativeTimelineSwipeRange.limit) 项")
                            Text("横向滑动多选").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu("更多操作") {
                            Button("批量整理", systemImage: "slider.horizontal.3") { batchEdit = true }
                            Button("用所选影像写日记", systemImage: "book") {
                                diaryRequest = NativeDiaryRequest(day: chosen.first?.day, items: chosen)
                            }
                        }.disabled(chosen.isEmpty)
                        Button("分享所选") { shareRequest = NativeShareRequest(items: chosen) }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
                    }.padding().background(.regularMaterial)
                }
            }
            .alert("一次最多选择 \(NativeTimelineSwipeRange.limit) 项", isPresented: $selectionLimit) { Button("知道了", role: .cancel) { } }
            .sheet(item: $shareRequest) { request in
                NativeSharingView(session: store.session, day: request.day, selectedItems: request.items, input: request.scope)
            }
            .sheet(isPresented: $showingMemories) { NativeFamilyMemories(store: store) }
            .sheet(isPresented: $showingAge) { NativeFamilyAge(store: store) }
            .albumDestination($destination, session: store.session)
            .navigationDestination(isPresented: $showingOrganization) {
                NativeOrganizationHomeView(session: store.session, onUpdated: { Task { await store.reloadLoadedPages() } })
                    .toolbar(.visible, for: .navigationBar)
            }
            .navigationDestination(isPresented: $showingPhotoMap) {
                NativePhotoMap(timeline: store, onMediaChanged: { Task { await store.reloadLoadedPages() } })
                    .toolbar(.visible, for: .navigationBar)
            }
            .sheet(isPresented: $showingFilter) {
                NativeTimelineFilters(store: store, showsBatch: true)
            }
            .navigationDestination(isPresented: $showingAISearch) {
                NativeAISearch(store: store, onUpdated: { Task { await store.reloadLoadedPages() } })
            }
            .sheet(isPresented: $showingTrash) { NativeMediaTrash(store: store) }
            .fullScreenCover(isPresented: $showingBatches) {
                NavigationStack {
                    NativeBatchesView(timeline: store)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { showingBatches = false }
                            }
                        }
                }
            }
            .sheet(item: $editingItem, onDismiss: revealEditedArchive) { item in
                if item.kind == "event" {
                    NativeDiaryEditor(session: store.session, profiles: store.profiles, existing: item) { Task { await store.reloadLoadedPages() } }
                } else {
                    NativeMediaInfo(session: store.session, item: item, profiles: store.profiles) { movedItem in
                        if let movedItem { pendingArchiveLocation = movedItem }
                        else { Task { await store.reloadLoadedPages() } }
                    }
                }
            }
            .sheet(item: $diaryRequest) { request in
                NativeDiaryEditor(session: store.session, profiles: store.profiles, request: request) {
                    chosen = []
                    selecting = false
                    Task { await store.load() }
                }
            }
            .sheet(isPresented: Binding(get: { daySettings != nil }, set: { if !$0 { daySettings = nil } })) {
                if let day = daySettings { NativeDaySettings(store: store, day: day) }
            }
            .sheet(isPresented: $batchEdit) {
                NativeBatchMediaEditor(store: store, items: chosen) {
                    chosen = []
                    selecting = false
                }
            }
            .fullScreenCover(item: $selectedItem, onDismiss: {
                revealEditedArchive()
                if store.favoritesOnly && store.needsLoad { Task { await store.reloadLoadedPages() } }
            }) { item in
                if item.kind == "event" {
                    NativeDiaryPreview(session: store.session, initial: item, profiles: store.profiles,
                                       shareScope: store.shareScope(), onChanged: { Task { await store.reloadLoadedPages() } })
                } else {
                    NativeTimelineMediaPager(store: store, initial: item) { pendingArchiveLocation = $0 }
                }
            }
    }

    private func revealEditedArchive() {
        guard let item = pendingArchiveLocation else { return }
        pendingArchiveLocation = nil
        dateRail.hide(reset: true)
        scrubDay = nil
        readingPosition = nil
        returningToStart = false
        railHeld = false
        collapsedMonths[String(item.day.prefix(7))] = false
        scrollRevision += 1
        store.locate(item)
        loadRequest += 1
    }

    private func selectLoadedDay(_ items: [NativeTimelineItem]) {
        let media = items.filter { $0.kind == "media" }
        guard !media.isEmpty else { return }
        chosen = Array(media.prefix(NativeTimelineSwipeRange.limit))
        selecting = true
        selectionLimit = media.count > NativeTimelineSwipeRange.limit
    }

    private func isSelectableMedia(_ item: NativeTimelineItem) -> Bool {
        item.kind == "media" && item.editable(by: store.session.account)
    }

    private func toggleSelection(_ item: NativeTimelineItem) {
        if let index = chosen.firstIndex(where: { $0.id == item.id }) { chosen.remove(at: index) }
        else if chosen.count < NativeTimelineSwipeRange.limit { chosen.append(item) }
        else { selectionLimit = true }
    }

    private var swipeSelection: NativeTimelineScrollReader.SwipeSelection? {
        guard isActive, selecting, store.session.canEdit else { return nil }
        return .init(canStart: { selectionTarget(at: $0) != nil }, begin: beginSwipe, move: moveSwipe, finish: finishSwipe)
    }

    private func selectionTarget(at point: CGPoint) -> Int? {
        viewport.selectionFrames.first { $0.value.contains(point) }?.key
    }

    private func beginSwipe(at point: CGPoint) {
        guard let anchor = selectionTarget(at: point) else { return }
        viewport.swipe = NativeTimelineSwipeRange(anchor: anchor, initial: chosen)
        moveSwipe(to: point)
    }

    private func moveSwipe(to point: CGPoint) {
        guard var swipe = viewport.swipe, let endpoint = selectionTarget(at: point), endpoint != swipe.endpoint,
              let selection = swipe.selection(through: endpoint, in: store.mediaPages(store.items).filter(isSelectableMedia)) else { return }
        swipe.endpoint = endpoint
        swipe.reachedLimit = selection.reachedLimit
        viewport.swipe = swipe
        if selection.items.map(\.id) != chosen.map(\.id) { chosen = selection.items }
    }

    private func finishSwipe(cancelled: Bool) {
        guard let swipe = viewport.swipe else { return }
        viewport.swipe = nil
        guard selecting else { return }
        if cancelled { chosen = swipe.initial }
        else if swipe.reachedLimit { selectionLimit = true }
    }
}

private struct NativeTimelineYearMenu: View {
    @Binding var year: Int?
    let availableYears: [Int]?
    let retry: () -> Void

    private var choices: [Int] {
        let options = availableYears ?? []
        guard let year, !options.contains(year) else { return options }
        return (options + [year]).sorted(by: >)
    }

    var body: some View {
        Menu {
            Picker("年份", selection: $year) {
                Text("全部年份").tag(nil as Int?)
                ForEach(choices, id: \.self) { option in
                    Text("\(option, format: .number.grouping(.never))年").tag(Optional(option))
                }
            }
            .pickerStyle(.inline)
            if availableYears == nil {
                Button("读取年份", systemImage: "arrow.clockwise", action: retry)
            }
        } label: {
            HStack(spacing: 5) {
                if let year { Text("\(year, format: .number.grouping(.never))年") }
                else { Text("全部年份") }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("timeline-year")
    }
}

private struct MediaReorderGesture: ViewModifier {
    let enabled: Bool
    let token: String
    let item: NativeTimelineItem
    let store: NativeTimelineStore
    @State private var targeted = false

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { NSItemProvider(object: "\(token):\(item.id)" as NSString) }
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: targeted ? 2 : 0).allowsHitTesting(false) }
                .onDrop(of: [UTType.plainText], isTargeted: $targeted, perform: { (providers: [NSItemProvider]) -> Bool in
                    guard let provider = providers.first, provider.canLoadObject(ofClass: NSString.self) else { return false }
                    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                        guard let value = value as? String, value.hasPrefix(token + ":"),
                              let id = Int(value.dropFirst(token.count + 1)) else { return }
                        Task { @MainActor in
                            guard let source = store.items.first(where: { $0.kind == "media" && $0.id == id }) else { return }
                            await store.reorder(source, relativeTo: item)
                        }
                    }
                    return true
                })
        } else { content }
    }
}

private struct NativeTimelineMediaPager: View {
    @ObservedObject var store: NativeTimelineStore
    let onArchiveMoved: ((NativeTimelineItem) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [NativeTimelineItem]
    @State private var selection: String
    @State private var uploadTotal: Int
    @State private var uploadDayTotals: [String: Int] = [:]
    @State private var paging = false
    @State private var pendingStep: Int?

    init(store: NativeTimelineStore, initial: NativeTimelineItem, onArchiveMoved: ((NativeTimelineItem) -> Void)? = nil) {
        self.store = store
        self.onArchiveMoved = onArchiveMoved
        let media = store.mediaPages(store.items)
        _pages = State(initialValue: !media.contains(where: { $0.stableID == initial.stableID }) ? [initial] : media)
        _selection = State(initialValue: initial.stableID)
        _uploadTotal = State(initialValue: store.total)
    }

    var body: some View {
        let activeIndex = pages.firstIndex { $0.stableID == selection }
        let activeItem = activeIndex.map { pages[$0] }
        Group {
            if let activeIndex, let item = activeItem {
                NativeMediaDetail(
                    session: store.session, initial: item, profiles: store.profiles,
                    pagePosition: position(at: activeIndex),
                    previous: activeIndex > 0 || store.hasNewer ? { move(-1) } : nil,
                    next: activeIndex + 1 < pages.count || store.cursor != nil ? { move(1) } : nil,
                    onSaved: { Task { await store.reloadLoadedPages() } },
                    onDeleted: { remove(item) },
                    allowsPinning: store.favoritesOnly,
                    offersArchive: !store.isFocused || store.showingUploads,
                    onArchiveMoved: onArchiveMoved,
                    previousItem: activeIndex > 0 ? pages[activeIndex - 1] : nil,
                    nextItem: activeIndex + 1 < pages.count ? pages[activeIndex + 1] : nil
                )
            }
        }
        .background(.black)
        .task(id: selection) {
            guard let activeIndex else { return }
            if activeIndex >= pages.count - 2, store.cursor != nil { await extend(1) }
            else if activeIndex <= 1, store.hasNewer { await extend(-1) }
        }
        .task(id: activeItem.map(store.groupDay)) {
            guard store.usesUploadOrder, let activeItem else { return }
            let day = store.groupDay(activeItem)
            guard uploadDayTotals[day] == nil, store.cursor != nil,
                  pages.last.map(store.groupDay) == day else { return }
            if let count = try? await store.uploadDayTotal(day), !Task.isCancelled {
                uploadDayTotals[day] = count
            }
        }
    }

    private func position(at index: Int) -> NativePreviewPosition {
        let item = pages[index]
        let day = store.groupDay(item)
        let heading = day.replacingOccurrences(of: "-", with: ".")
        if let position = item.media_position {
            return NativePreviewPosition(withinDay: "当天 \(position.day_index) / \(position.day_total)",
                                         overall: "全部 \(position.index) / \(position.total)")
        }
        let sameDay = pages.filter { store.groupDay($0) == day }
        let dayIndex = (sameDay.firstIndex { $0.stableID == item.stableID } ?? 0) + 1
        let completeBefore = store.anchorMediaID == nil || store.archiveExpanded && !store.hasNewer
        let wholeDay = (completeBefore || pages.first.map(store.groupDay) != day) &&
                       (store.cursor == nil || pages.last.map(store.groupDay) != day)
        let dayTotal = uploadDayTotals[day] ?? (wholeDay ? sameDay.count : nil)
        let overall = store.usesUploadOrder && uploadTotal >= pages.count
            ? "全部 \(index + 1) / \(uploadTotal)"
            : "\(completeBefore && store.cursor == nil ? "全部" : "已加载") \(index + 1) / \(pages.count)"
        return NativePreviewPosition(uploadDay: store.usesUploadOrder ? "上传 · \(heading)" : nil,
                                     withinDay: dayTotal.map { "当天 \(dayIndex) / \($0)" } ?? "当天已加载 \(dayIndex) / \(sameDay.count)",
                                     overall: overall)
    }

    private func move(_ step: Int) {
        if selectAdjacent(step) { pendingStep = nil; return }
        pendingStep = step
        Task { await extend(step) }
    }

    @discardableResult
    private func selectAdjacent(_ step: Int) -> Bool {
        guard let index = pages.firstIndex(where: { $0.stableID == selection }),
              pages.indices.contains(index + step) else { return false }
        selection = pages[index + step].stableID
        return true
    }

    private func extend(_ step: Int) async {
        guard !paging else { return }
        paging = true
        defer {
            paging = false
            if let pendingStep {
                self.pendingStep = nil
                selectAdjacent(pendingStep)
            }
        }
        while !Task.isCancelled {
            let known = Set(pages.map(\.stableID))
            let loaded = store.mediaPages(store.items)
            if let first = loaded.firstIndex(where: { known.contains($0.stableID) }),
               let last = loaded.lastIndex(where: { known.contains($0.stableID) }) {
                let leading = loaded[..<first]
                let trailing = loaded[(last + 1)...]
                if !leading.isEmpty || !trailing.isEmpty {
                    pages = Array(leading) + pages + Array(trailing)
                    if step > 0 ? !trailing.isEmpty : !leading.isEmpty { return }
                }
            }
            // The timeline underneath can already be loading the same cursor.
            if store.loading {
                for await loading in store.$loading.values where !loading { break }
                continue
            }
            let edge = (step > 0 ? store.items.last : store.items.first)?.stableID
            if step > 0, store.cursor != nil {
                await store.load(more: true)
            } else if step < 0, store.hasNewer {
                await store.loadNewer()
            } else {
                return
            }
            if (step > 0 ? store.items.last : store.items.first)?.stableID == edge { return }
        }
    }

    private func remove(_ item: NativeTimelineItem) {
        guard let index = pages.firstIndex(where: { $0.stableID == item.stableID }) else { return }
        pages.remove(at: index)
        if let position = item.media_position {
            for offset in pages.indices {
                let sameDay = store.groupDay(pages[offset]) == store.groupDay(item)
                pages[offset].media_position?.remove(position, sameDay: sameDay)
            }
        } else if store.usesUploadOrder {
            uploadTotal -= 1
            uploadDayTotals[store.groupDay(item)]? -= 1
        }
        if store.showingUploads {
            store.focusOnUploads(pages.map(\.id))
        } else if store.anchorMediaID == item.id {
            if !pages.isEmpty { store.locate(pages[min(index, pages.count - 1)], expandingArchive: store.archiveExpanded) }
            else { store.focusOnUploads([]) }
        }
        if pages.isEmpty { dismiss() }
        else { selection = pages[min(index, pages.count - 1)].stableID }
        Task { await store.load() }
    }
}

struct NativeMediaDetail: View {
    private enum InfoAnchor { case preview, details }

    private struct Playback {
        enum Phase { case preparing, transcoding, visible, ended }

        let mediaID: Int
        var player: AVPlayer?
        var phase: Phase = .preparing
        var audioRequested = false
    }

    // Audio session changes can block and must run in order when switching previews.
    private static let audioQueue = DispatchQueue(label: "family.yearly.preview-audio", qos: .userInitiated)

    @ObservedObject var session: NativeSession
    let initial: NativeTimelineItem
    let profiles: [UploadProfile]
    let pagePosition: NativePreviewPosition?
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let onSaved: () -> Void
    let onDeleted: () -> Void
    var allowsPinning = false
    var offersArchive = false
    var onArchiveMoved: ((NativeTimelineItem) -> Void)? = nil
    var initialPlaybackSeconds: Double? = nil
    var restoreFromTrash: (() async throws -> Void)? = nil
    var previousItem: NativeTimelineItem? = nil
    var nextItem: NativeTimelineItem? = nil
    var onViewed: ((NativeTimelineItem) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detail: NativeTimelineItem?
    @State private var activeMediaID: Int?
    @State private var displayedMediaID: Int?
    @State private var reportedMediaID: Int?
    @State private var draggingPage = false
    @State private var savingPin = false
    @State private var pinOverride: (id: Int, value: Bool)?
    @State private var pinError = ""
    private var isPinned: Bool {
        if let pinOverride, pinOverride.id == initial.id { return pinOverride.value }
        return item.is_pinned ?? initial.is_pinned ?? false
    }
    @State private var savingFavorite = false
    @State private var favoriteOverride: (id: Int, value: Bool)?
    @State private var favoriteError = ""
    private var isFavorite: Bool {
        if let favoriteOverride, favoriteOverride.id == initial.id { return favoriteOverride.value }
        return item.is_favorite == true
    }
    @State private var playback: Playback?
    @State private var playbackMessage = ""
    @State private var message = ""
    @State private var observation: NSKeyValueObservation?
    @State private var playbackTask: Task<Void, Never>?
    @State private var startedAutomaticPlayback = false
    @State private var showingInfo = false
    @State private var showingNotes = false
    @State private var album: NativeAlbumRoute?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var fullScreen = false
    @State private var systemFullScreen = false
    @State private var viewingDetails = false
    @State private var pullFromPhoto: Bool?
    @State private var detailAttempt = 0
    @State private var detailError = ""
    @State private var captureLocation: NativeCaptureLocation?
    @State private var movedArchiveItem: NativeTimelineItem?
    @State private var showingShare = false
    @State private var zoom = 1.0
    @State private var imageScale = 1.0
    @State private var offset: CGSize = .zero
    @State private var dragOrigin: CGSize = .zero
    @State private var confirmingDelete = false
    @State private var deleteUnavailable = false
    @State private var showingPeople = false
    @State private var savingToPhotos = false
    @State private var previewSaveTask: Task<Void, Never>?
    @State private var deleting = false
    @State private var restoring = false
    private var item: NativeTimelineItem { detail.flatMap { $0.id == initial.id ? $0 : nil } ?? initial }
    private var inTrash: Bool { restoreFromTrash != nil }
    private var canSavePreview: Bool { !inTrash && item.primary != nil && !savingToPhotos && !deleting }
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                ScrollViewReader { reader in
                    VStack(spacing: 4) {
                        inspectablePreview
                        if !fullScreen {
                            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.white).padding(.horizontal) }
                            if !inTrash, let restriction = item.privacyRestriction {
                                NativeMediaPrivacyBadge(restriction: restriction)
                            }
                            if item.kind == "media" && !item.childAgeCaption.isEmpty && verticalSizeClass != .compact && zoom == 1 {
                                Text(item.childAgeCaption).font(.caption).foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(2).padding(.horizontal)
                            }
                            if inTrash, let filename = item.primary?.original_filename {
                                Text(filename).font(.caption).foregroundStyle(.white).padding(.horizontal)
                            }
                            previewControls(reader)
                                .disabled(savingToPhotos)
                                .padding(.bottom, zoom == 1 && inTrash ? 8 : 0)
                            if !inTrash && zoom == 1 { photoActions }
                            if zoom != 1 {
                                Button("适应屏幕") { resetZoom() }.padding(.bottom).foregroundStyle(.white)
                            }
                        }
                    }
                    .onChange(of: fullScreen) { expanded in
                        if expanded { reader.scrollTo(InfoAnchor.preview, anchor: .top) }
                    }
                }
            }
            .disabled(deleting || restoring)
            .modifier(NativePreviewFullScreen(isFullScreen: $fullScreen, available: !savingToPhotos && !deleting && !restoring))
            .navigationTitle(item.label).navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { stop(); dismiss() }.labelStyle(.iconOnly).disabled(restoring).accessibilityIdentifier("media-close")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let restoreFromTrash {
                        if restoring {
                            ProgressView().accessibilityLabel("正在恢复")
                        } else if item.editable(by: session.account) {
                            Button("恢复") { Task { await restore(restoreFromTrash) } }
                        }
                    } else {
                        HStack {
                            Menu {
                                if let owner = item.owner_name, !owner.isEmpty {
                                    Label("上传人 · " + owner, systemImage: "person.crop.circle")
                                }
                                if let location = NativeCaptureLocation(item) {
                                    Button("查看拍摄位置", systemImage: "mappin.and.ellipse") { stop(); captureLocation = location }
                                }
                                if session.isAdmin {
                                    Button("确认人物与宠物", systemImage: "person.crop.rectangle") { stop(); showingPeople = true }
                                }
                                savePreviewButton
                                if session.canEdit {
                                    Button("移到回收站", systemImage: "trash", role: .destructive) {
                                        if item.editable(by: session.account) { confirmingDelete = true }
                                        else { deleteUnavailable = true }
                                    }
                                    .disabled(savingToPhotos || deleting)
                                }
                            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("影像操作")
                        }
                    }
                }
            }
            .albumDestination($album, session: session)
            .interactiveDismissDisabled(restoring || viewingDetails || zoom > 1)
            .task(id: initial.id) {
                if activeMediaID == initial.id, playback?.player != nil { return }
                if activeMediaID != initial.id {
                    pinOverride = nil
                    pinError = ""
                    favoriteOverride = nil
                    favoriteError = ""
                    activeMediaID = initial.id
                    displayedMediaID = nil
                    reportedMediaID = nil
                }
                stop()
                message = ""
                resetZoom()
                startedAutomaticPlayback = false
                startAutomaticPlaybackIfNeeded()
            }
            .task(id: "\(initial.id)-\(detailAttempt)") {
                if detail?.id != initial.id { detail = nil }
                detailError = ""
                guard !inTrash else { return }
                do {
                    let current: NativeTimelineItem = try await session.get("/media/\(initial.id)", refresh: allowsPinning)
                    try Task.checkCancellation()
                    detail = current
                    startAutomaticPlaybackIfNeeded()
                } catch { if !Task.isCancelled { detailError = friendly(error) } }
            }
            .alert("收藏操作失败", isPresented: Binding(get: { !favoriteError.isEmpty }, set: { if !$0 { favoriteError = "" } })) {
                Button("重试") { saveFavorite(!isFavorite) }
                Button("取消", role: .cancel) {}
            } message: { Text(favoriteError) }
            .alert("置顶操作失败", isPresented: Binding(get: { !pinError.isEmpty }, set: { if !$0 { pinError = "" } })) {
                Button("好", role: .cancel) {}
            } message: { Text(pinError) }
            .alert("暂时无法操作", isPresented: $deleteUnavailable) {
                Button("好", role: .cancel) {}
            }
            .alert("移到回收站？", isPresented: $confirmingDelete) {
                Button("移到回收站", role: .destructive) { Task { await trash() } }
                Button("取消", role: .cancel) {}
            } message: { Text("可以从时间线的回收站恢复这项影像。") }
            .sheet(isPresented: $showingShare) { NativeSharingView(session: session, day: item.day, selectedItems: [item]) }
            .sheet(item: $captureLocation) { location in
                NavigationStack {
                    NativeCaptureMap(location: location)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { captureLocation = nil } } }
                }
            }
            .sheet(isPresented: $showingPeople) {
                NavigationStack {
                    NativeMemoryReviewView(session: session, mediaID: item.id, onUpdated: onSaved)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showingPeople = false } } }
                }
            }
            .sheet(isPresented: $showingNotes) { NativeFamilyNotes(session: session, mediaID: item.id) }
            .sheet(isPresented: $showingInfo, onDismiss: openMovedArchive) {
                NativeMediaInfo(session: session, item: item, profiles: profiles) { movedItem in
                    if let movedItem, onArchiveMoved != nil {
                        movedArchiveItem = movedItem
                    } else {
                        onSaved()
                        detailAttempt += 1
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: DispatchQueue.main)) { notification in
                guard item.media_type == "live_photo", playback?.mediaID == item.id,
                      playback?.phase == .visible, let ended = notification.object as? AVPlayerItem,
                      ended === playback?.player?.currentItem else { return }
                playback?.phase = .ended
                releasePlaybackAudio()
            }
            .onDisappear {
                if !systemFullScreen { stop() }
                previewSaveTask?.cancel()
            }
            .onChange(of: scenePhase) { phase in
                guard phase != .active else { return }
                if systemFullScreen { playback?.player?.pause() }
                else { stop() }
            }
            .task(id: viewableID) {
                guard let id = viewableID, reportedMediaID != id, !Task.isCancelled else { return }
                reportedMediaID = id
                onViewed?(initial)
                Task { try? await session.recordMediaVisit(id) }
            }
        }
    }

    private var viewableID: Int? {
        guard !inTrash, scenePhase == .active, !draggingPage, activeMediaID == initial.id,
              displayedMediaID == initial.id || (playback?.mediaID == initial.id && playback?.phase == .visible)
        else { return nil }
        return initial.id
    }

    private var inspectablePreview: some View {
        GeometryReader { viewport in
            let height = viewport.size.height
            let travel = height * 0.64
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    GeometryReader { hero in
                        let top = hero.frame(in: .named("mediaDetailsScroll")).minY
                        let displacement = min(travel, max(0, -top))
                        NativePreviewPager(item: item, previousItem: previousItem, nextItem: nextItem,
                                           previous: previous, next: next,
                                           swipeEnabled: pagePosition != nil && zoom == 1 && !savingToPhotos && !deleting && !restoring,
                                           onDragChanged: { draggingPage = $0 }) { page, active in
                            mediaSurface(page, active: active, stillHeight: height)
                        }
                        .frame(height: height - displacement)
                        .offset(y: displacement)
                        .onChange(of: top < -20) { viewingDetails = $0 }
                    }
                    .frame(height: height)
                    .id(InfoAnchor.preview)
                    Color.clear.frame(height: 1).id(InfoAnchor.details).accessibilityHidden(true)
                    VStack(spacing: 4) {
                        NativeMediaDetailsPanel(item: item, visible: viewingDetails, edit: !inTrash && item.editable(by: session.account) ? {
                            stop(); showingInfo = true
                        } : nil) { location in
                            stop(); captureLocation = location
                        }
                        if !detailError.isEmpty {
                            Text(detailError).font(.caption).foregroundStyle(.white).padding(.horizontal)
                            Button("重试详情") { detailAttempt += 1 }.frame(minHeight: 44)
                        } else if !inTrash && detail == nil {
                            ProgressView("正在读取拍摄信息…").tint(.white).foregroundStyle(.white)
                        }
                    }
                    .frame(minHeight: travel, alignment: .top)
                    .frame(maxWidth: .infinity)
                }
            }
            .coordinateSpace(name: "mediaDetailsScroll")
            .simultaneousGesture(pullDownToClose)
            .scrollDisabled(fullScreen || zoom > 1 || savingToPhotos || deleting || restoring)
        }
    }

    private var pullDownToClose: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .onChanged { drag in
                if pullFromPhoto == nil {
                    pullFromPhoto = !viewingDetails && zoom == 1 && drag.translation.height > abs(drag.translation.width)
                }
            }
            .onEnded { drag in
                defer { pullFromPhoto = nil }
                guard pullFromPhoto == true, !viewingDetails, zoom == 1,
                      !savingToPhotos, !deleting, !restoring, !inTrash,
                      item.media_type != "video", drag.translation.height > 110,
                      drag.translation.height > 1.6 * abs(drag.translation.width) else { return }
                stop()
                dismiss()
            }
    }

    private var photoActions: some View {
        HStack(spacing: 0) {
            Button { saveFavorite(!isFavorite) } label: {
                actionLabel(isFavorite ? "已收藏" : "收藏", isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? Color(red: 1, green: 0.46, blue: 0.51) : .white)
                    .opacity(savingFavorite ? 0.35 : 1)
                    .overlay { if savingFavorite { ProgressView().tint(.white) } }
            }
            .disabled(savingFavorite || savingPin || item.is_favorite == nil)
            .accessibilityLabel(savingFavorite ? "正在保存收藏" : isFavorite ? "取消收藏" : "收藏")
            .accessibilityIdentifier("media-favorite")
            if allowsPinning && isFavorite {
                Button { savePin(!isPinned) } label: {
                    actionLabel(isPinned ? "取消置顶" : "置顶", isPinned ? "pin.fill" : "pin")
                        .opacity(savingPin ? 0.35 : 1)
                        .overlay { if savingPin { ProgressView().tint(.white) } }
                }
                .disabled(savingPin || savingFavorite)
                .accessibilityLabel(isPinned ? "取消置顶" : "置顶")
                .accessibilityIdentifier("media-favorite-pin")
            }
            Button { stop(); showingNotes = true } label: {
                actionLabel("补记", "text.bubble")
            }.accessibilityLabel("家人补记").accessibilityIdentifier("media-notes")
            if offersArchive {
                Button { stop(); album = .archive(item) } label: { actionLabel("归档日", "calendar") }
                    .accessibilityLabel("跳到归档位置").accessibilityIdentifier("media-archive")
            }
            let editable = item.editable(by: session.account)
            Button { stop(); showingInfo = true } label: {
                actionLabel(editable ? "编辑" : "信息", editable ? "square.and.pencil" : "info.circle")
            }.accessibilityLabel(editable ? "编辑影像" : "影像信息").accessibilityIdentifier("media-info")
            if editable && !item.sharingLocked {
                Button { stop(); showingShare = true } label: { actionLabel("分享", "square.and.arrow.up") }
                    .accessibilityLabel("分享这项影像")
            }
        }
        .buttonStyle(.plain).foregroundStyle(.white).padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private func actionLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
            if verticalSizeClass != .compact {
                Text(title).font(.caption2.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }

    private func savePin(_ value: Bool) {
        guard allowsPinning, isFavorite, !savingFavorite, !savingPin else { return }
        let id = initial.id
        savingPin = true
        Task {
            defer { savingPin = false }
            do {
                try await session.setFavoritePin(id, pinned: value)
                if activeMediaID == id { pinOverride = (id, value) }
                // Refresh the grid while keeping the open pager on the same media.
                onSaved()
            } catch is CancellationError { }
            catch { if activeMediaID == id { pinError = friendly(error) } }
        }
    }

    private func saveFavorite(_ value: Bool) {
        guard !inTrash, !savingFavorite, !savingPin, value != isFavorite else { return }
        let id = initial.id
        savingFavorite = true
        Task {
            defer { savingFavorite = false }
            do {
                try await session.setFavorite(id, to: value)
                if activeMediaID == id {
                    favoriteOverride = (id, value)
                    if !value { pinOverride = (id, false) }
                }
            } catch {
                if activeMediaID == id { favoriteError = friendly(error) }
            }
        }
    }

    @ViewBuilder private func previewControls(_ reader: ScrollViewProxy) -> some View {
        let information = Button {
            if zoom > 1 { resetZoom() }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                reader.scrollTo(viewingDetails ? InfoAnchor.preview : .details,
                                anchor: viewingDetails ? .top : UnitPoint(x: 0.5, y: 0.36))
            }
        } label: {
            Label(item.previewDateTime, systemImage: viewingDetails ? "info.circle.fill" : "info.circle")
                .font(.headline).multilineTextAlignment(.center)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(viewingDetails ? "收起影像详情" : "查看影像详情")
        .accessibilityValue(item.previewDateTime)

        if let pagePosition {
            NativePreviewControls(previous: previous, next: next) {
                VStack(spacing: 2) {
                    information
                    if let uploadDay = pagePosition.uploadDay { Text(uploadDay) }
                    if let withinDay = pagePosition.withinDay {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { Text(withinDay); Text(pagePosition.overall) }
                            VStack(spacing: 2) { Text(withinDay); Text(pagePosition.overall) }
                        }
                    } else { Text(pagePosition.overall) }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.85))
            }
        } else {
            information.foregroundStyle(.white)
        }
    }

    private func mediaSurface(_ page: NativeTimelineItem, active: Bool, stillHeight: CGFloat) -> some View {
        let live = page.media_type == "live_photo"
        let video = page.media_type == "video"
        let currentPlayback = active && playback?.mediaID == page.id ? playback : nil
        let showsPoster = currentPlayback?.phase != .visible
        let preparing = currentPlayback?.phase == .preparing
        let transcoding = currentPlayback?.phase == .transcoding
        let ended = currentPlayback?.phase == .ended

        // Keep the last video frame behind the still if the photo preview is delayed.
        return Color.black
            .overlay {
                if let player = currentPlayback?.player {
                    NativePreviewVideo(player: player, showsControls: video, loopVideo: video,
                                       systemFullScreen: $systemFullScreen) { readyPlayer in
                        guard playback?.phase == .preparing else { return }
                        startPlayback(readyPlayer)
                    }
                    .frame(height: live ? stillHeight : nil)
                    .allowsHitTesting(video && !showsPoster)
                    .accessibilityHidden(live || showsPoster)
                }
            }
            .overlay {
                if let file = page.primary {
                    NativeMediaImage(session: session, mediaID: page.id, fileID: file.id,
                                     purpose: video ? "thumbnail" : "preview",
                                     inTrash: inTrash, background: .black, showsStatus: active, preloadsThumbnail: !active,
                                     showsLoadingPlaceholder: showsPoster && !ended,
                                     onDisplayed: active && showsPoster && activeMediaID == page.id ? { displayedMediaID = page.id } : nil)
                        .frame(height: video ? nil : stillHeight)
                        .foregroundStyle(.white).tint(.white)
                        .opacity(showsPoster ? 1 : 0)
                        .animation(ended && !reduceMotion ? .easeOut(duration: 0.16) : nil, value: showsPoster)
                        .allowsHitTesting(showsPoster)
                        .accessibilityHidden(!showsPoster)
                } else if inTrash && !video {
                    Text("影像预览暂时不可用").foregroundStyle(.white)
                }
            }
            .scaleEffect(active ? zoom : 1).offset(active ? offset : .zero)
            .gesture(DragGesture().onChanged { value in
                offset = CGSize(width: dragOrigin.width + value.translation.width, height: dragOrigin.height + value.translation.height)
            }.onEnded { _ in dragOrigin = offset }, including: active && zoom > 1 ? .all : .subviews)
            .simultaneousGesture(MagnificationGesture().onChanged {
                zoom = min(4, max(1, imageScale * $0))
            }.onEnded { _ in
                imageScale = zoom
                if zoom == 1 { offset = .zero; dragOrigin = .zero }
            }, including: active && !video ? .all : .subviews)
            .gesture(TapGesture(count: 2).onEnded { saveFavorite(true) }
                .exclusively(before: TapGesture().onEnded {
                    if live { play() }
                    else if !viewingDetails && !savingToPhotos && !voiceOver {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { fullScreen.toggle() }
                    }
                }),
                including: active && !video && !inTrash && (live || displayedMediaID == page.id) ? .all : .subviews)
            .gesture(TapGesture().onEnded {
                if live { play() }
                else if !viewingDetails && !voiceOver { fullScreen.toggle() }
            }, including: active && !video && inTrash ? .all : .subviews)
            .clipped()
            .overlay {
                if active && video && showsPoster && !transcoding { videoPlayControl(preparing: preparing) }
            }
            .overlay(alignment: .topLeading) {
                if active && live { liveBadge }
            }
            .overlay(alignment: .bottom) {
                if active && (transcoding || !playbackMessage.isEmpty || (live && preparing)) {
                    Group {
                        if transcoding { ProgressView("转码中") }
                        else if !playbackMessage.isEmpty { Text(playbackMessage) }
                        else { ProgressView("正在准备预览…") }
                    }
                    .font(.caption).foregroundStyle(.white).tint(.white)
                    .multilineTextAlignment(.center)
                    .padding(10).background(.black.opacity(0.72), in: Capsule()).padding(12)
                    .allowsHitTesting(false)
                }
            }
            .contextMenu {
                if active && canSavePreview { savePreviewButton }
            }
    }

    private func openMovedArchive() {
        guard let movedArchiveItem, let onArchiveMoved else { return }
        self.movedArchiveItem = nil
        onArchiveMoved(movedArchiveItem)
        dismiss()
    }

    private func resetZoom() {
        zoom = 1
        imageScale = 1
        offset = .zero
        dragOrigin = .zero
    }

    private var savePreviewButton: some View {
        Button("保存预览到相册", systemImage: "square.and.arrow.down") {
            previewSaveTask = Task { await savePreviewToPhotos() }
        }
        .disabled(!canSavePreview)
    }

    private func savePreviewToPhotos() async {
        guard canSavePreview else { return }
        stop()
        savingToPhotos = true
        message = "正在保存预览到相册…"
        defer { savingToPhotos = false; previewSaveTask = nil }
        do {
            let current: NativeTimelineItem
            if let detail, detail.id == initial.id {
                current = detail
            } else {
                current = try await session.get("/media/\(initial.id)")
            }
            try await NativePhotoExport.save(current, session: session)
            message = current.media_type == "live_photo" ? "实况照片预览已保存到系统相册。" : "预览已保存到系统相册。"
        } catch {
            if !Task.isCancelled { message = friendly(error) }
        }
    }

    private func trash() async {
        guard !deleting, !savingToPhotos else { return }
        guard item.editable(by: session.account) else { deleteUnavailable = true; return }
        deleting = true
        defer { deleting = false }
        do {
            try await session.write("/media/\(initial.id)", method: "DELETE", json: [:])
            stop()
            onDeleted()
        } catch let error as NativeAPIError where error.status == 403 && session.account?.role == "member" {
            deleteUnavailable = true
        } catch { message = friendly(error) }
    }

    private func restore(_ action: () async throws -> Void) async {
        guard !restoring else { return }
        stop()
        restoring = true
        message = ""
        defer { restoring = false }
        do {
            try await action()
            dismiss()
        } catch { message = friendly(error) }
    }

    private var liveBadge: some View {
        Button(action: play) {
            Label("LIVE", systemImage: "livephoto").padding(8).background(.regularMaterial, in: Capsule())
        }.buttonStyle(.plain).padding().accessibilityLabel("从头播放实况照片")
    }

    @ViewBuilder private func videoPlayControl(preparing: Bool) -> some View {
        if preparing {
            ProgressView()
                .tint(.white)
                .frame(width: 64, height: 64)
                .background(.black.opacity(0.64), in: Circle())
                .accessibilityLabel("正在准备视频")
        } else {
            Button(action: play) {
                Image(systemName: "play.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .offset(x: 2)
                    .frame(width: 64, height: 64)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.64), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放视频")
            .disabled(savingToPhotos)
        }
    }

    private func startAutomaticPlaybackIfNeeded() {
        guard !startedAutomaticPlayback else { return }
        switch item.media_type {
        case "video": guard item.primary != nil else { return }
        case "live_photo": guard item.motion != nil else { return }
        default: return
        }
        startedAutomaticPlayback = true
        play()
    }

    private func stop() {
        observation?.invalidate(); observation = nil
        playbackTask?.cancel(); playbackTask = nil
        playback?.player?.pause()
        releasePlaybackAudio()
        playback = nil
        playbackMessage = ""
    }

    private func play() {
        guard !savingToPhotos, !deleting, !restoring else { return }
        let target = item
        let live = target.media_type == "live_photo"
        guard let file = live ? target.motion : target.primary else {
            playbackMessage = live ? "实况照片缺少配对资源。" : "影像原件不可用。"
            return
        }
        if playback?.mediaID == target.id {
            if playback?.phase == .preparing || playback?.phase == .transcoding { return }
            if live, let player = playback?.player {
                playbackTask?.cancel()
                playbackTask = Task {
                    let seeked = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    if seeked && !Task.isCancelled { startPlayback(player) }
                }
                return
            }
        }
        stop()
        playback = Playback(mediaID: target.id)
        playbackTask = Task {
            do {
                var resource = try await session.previewResource(mediaID: target.id, fileID: file.id, purpose: "preview", inTrash: inTrash)
                while resource.url == nil && ["pending", "processing"].contains(resource.status) {
                    try Task.checkCancellation()
                    playback?.phase = .transcoding
                    try await Task.sleep(for: .seconds(5))
                    resource = try await session.previewResource(mediaID: target.id, fileID: file.id, purpose: "preview", inTrash: inTrash)
                }
                try Task.checkCancellation()
                guard let raw = resource.url, let url = AppConfiguration.httpsURL(raw) else {
                    throw UploadFailure(message: resource.status == "failed" ? "转码失败，暂时无法播放。" : "视频预览暂时不可用。")
                }
                playback?.phase = .preparing
                // AVPlayer receives only the backend's signed media URL, never login headers.
                let value = AVPlayer(url: url)
                value.actionAtItemEnd = .pause
                if let seconds = initialPlaybackSeconds {
                    await value.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    try Task.checkCancellation()
                }
                playback?.player = value
                observation = value.currentItem?.observe(\.status, options: [.initial, .new]) { playbackItem, _ in
                    guard playbackItem.status == .failed else { return }
                    Task { @MainActor in
                        guard playback?.player === value else { return }
                        stop()
                        playbackMessage = live ? "播放失败，请点 LIVE 重试。" : "播放失败，请点播放图标重试。"
                    }
                }
            } catch {
                if !Task.isCancelled {
                    stop()
                    playbackMessage = friendly(error)
                }
            }
        }
    }

    private func startPlayback(_ player: AVPlayer) {
        guard playback?.player === player else { return }
        if playback?.audioRequested == true {
            if playback?.phase == .visible { player.play() }
            return
        }
        playback?.audioRequested = true
        Self.audioQueue.async {
            let activation = Result {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .moviePlayback)
                try session.setActive(true)
            }
            DispatchQueue.main.async {
                guard playback?.player === player else { return }
                if case .failure(let error) = activation {
                    playback?.audioRequested = false
                    stop()
                    playbackMessage = friendly(error)
                    return
                }
                playback?.phase = .visible
                player.play()
            }
        }
    }

    private func releasePlaybackAudio() {
        guard playback?.audioRequested == true else { return }
        playback?.audioRequested = false
        Self.audioQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

private struct NativeScopedAlbum: View {
    @StateObject private var store: NativeTimelineStore
    let route: NativeAlbumRoute

    init(session: NativeSession, route: NativeAlbumRoute) {
        _store = StateObject(wrappedValue: route.makeStore(session: session))
        self.route = route
    }

    var body: some View {
        AnyView(NativeTimelineView(store: store, isActive: true, source: route, appendToDay: { _ in }))
    }
}

extension View {
    func albumDestination(_ destination: Binding<NativeAlbumRoute?>, session: NativeSession) -> some View {
        navigationDestination(isPresented: Binding(
            get: { destination.wrappedValue != nil },
            set: { if !$0 { destination.wrappedValue = nil } }
        )) {
            if let route = destination.wrappedValue {
                NativeScopedAlbum(session: session, route: route)
                    .toolbar(.visible, for: .navigationBar)
                    .tint(NativeTheme.accent)
            }
        }
    }
}

struct NativeAlbumPhoto: View {
    let session: NativeSession
    let item: NativeTimelineItem
    let file: NativeMediaFile?
    var showsFavorite = true
    var badgeTrailingInset: CGFloat = 0

    static func columns(for size: DynamicTypeSize) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 3, alignment: .top),
              count: size.isAccessibilitySize ? (size >= .accessibility3 ? 1 : 2) : 3)
    }

    var body: some View {
        Color(uiColor: .secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let file {
                    GeometryReader { geometry in
                        NativeMediaImage(session: session, mediaID: item.id, fileID: file.id, contentMode: .fill, showsStatus: false)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                } else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if showsFavorite && item.is_favorite == true {
                        Image(systemName: "heart.fill").font(.footnote.bold()).foregroundStyle(.white).shadow(radius: 2)
                    }
                    Spacer(minLength: 0)
                    if item.media_type == "video" { NativeVideoBadge(duration: item.videoDuration) }
                    else if item.media_type == "live_photo" {
                        Image(systemName: "livephoto").font(.footnote.weight(.medium))
                            .foregroundStyle(.white).padding(4).background(.black.opacity(0.52), in: Circle())
                    }
                }
                .padding(6).padding(.trailing, badgeTrailingInset)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
    }
}

private struct NativeAlbumDate: View {
    let day: String
    let count: Int
    let includeYear: Bool
    let ages: [NativeDayAge]
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let date = NativeDay.date(day)
        let locale = Locale(identifier: "zh_CN")
        let style = Date.FormatStyle.dateTime.month().day().locale(locale)
        let title = date.map { $0.formatted(includeYear && !Calendar.current.isDate($0, equalTo: Date(), toGranularity: .year) ? style.year() : style) } ?? day
        let weekday = date.map { $0.formatted(.dateTime.weekday(.abbreviated).locale(locale)) + " · " } ?? ""
        let heading = Text(title).font(.title3.bold())
        let detail = Text(weekday + "\(count) 项").font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
        let dateLine = HStack(spacing: 8) { heading; detail }
        let captions = ages.map(\.caption)
        let ageLine = Text(verbatim: captions.joined(separator: " · "))
            .font(.subheadline.weight(.medium)).foregroundStyle(NativeTheme.accent)
        ViewThatFits(in: .horizontal) {
            if !size.isAccessibilitySize {
                HStack(spacing: 12) {
                    dateLine
                    if !ages.isEmpty { ageLine }
                }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    if !size.isAccessibilitySize { dateLine.fixedSize() }
                    VStack(alignment: .leading, spacing: 2) { heading; detail }
                }
                if !ages.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ageLine.fixedSize()
                        Text(verbatim: captions.joined(separator: "\n"))
                            .font(.subheadline.weight(.medium)).foregroundStyle(NativeTheme.accent)
                    }
                }
            }.padding(.vertical, 3)
        }
        .fixedSize(horizontal: false, vertical: true)
        // Opening the rail may wrap the age. Keep the first row of photos in place.
        .frame(minHeight: ages.isEmpty ? 44 : 50, alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("album-day-\(day)")
    }
}
