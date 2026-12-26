import SwiftUI

/// Visibility belongs to this visit to the album. Pinning never changes the next launch.
@MainActor final class NativeDateRailState: ObservableObject {
    enum Mode { case hidden, handle, open, pinned }
    struct ReturnPoint: Identifiable {
        let id = UUID()
        let day: String
        let offset: CGFloat
    }

    @Published private(set) var mode = Mode.hidden
    @Published private(set) var showingDate = false
    @Published var previous: ReturnPoint?
    private var foldTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var deadline = 0.0
    var expanded: Bool { mode == .open || mode == .pinned }

    func toggle() {
        if expanded { hide(); return }
        mode = .open
        showingDate = true
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if !Task.isCancelled { self?.showingDate = false }
        }
        scheduleFold()
    }

    func hide(reset: Bool = false) {
        pause()
        mode = .hidden
        if reset { previous = nil }
    }

    func pin() {
        pause()
        mode = mode == .pinned ? .open : .pinned
        scheduleFold()
    }

    func pause() {
        foldTask?.cancel()
        foldTask = nil
        hintTask?.cancel()
        showingDate = false
    }

    func scrolled(quickly: Bool) {
        guard mode != .pinned else { return }
        if mode == .hidden {
            guard quickly, !UIAccessibility.isVoiceOverRunning else { return }
            mode = .handle
        }
        if showingDate { showingDate = false }
        scheduleFold()
    }

    func scheduleFold() {
        guard mode == .open || mode == .handle, !UIAccessibility.isVoiceOverRunning else { return }
        deadline = ProcessInfo.processInfo.systemUptime + (mode == .handle ? 1.85 : 2.5)
        // Reuse the pending timer during momentum scrolling.
        guard foldTask == nil else { return }
        foldTask = Task { [weak self] in
            while let deadline = self?.deadline, !Task.isCancelled {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    self?.hide()
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
        }
    }
}

struct NativeTimelineRail: View {
    @ObservedObject var state: NativeDateRailState
    let store: NativeTimelineStore
    let days: [String]
    let current: String
    let right: Bool
    let hold: (Bool) -> Void
    let select: (String) -> Void
    private var scale: NativeTimelineScale { store.railScale }
    @State private var labels: [NativeTimelineScale.Label] = []
    @State private var ticks: [String] = []
    @State private var dragRatio: Double?
    @GestureState private var dragging = false
    @State private var feedback = UISelectionFeedbackGenerator()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { state.expanded || dragRatio != nil }
    private var pinned: Bool { state.mode == .pinned }

    var body: some View {
        GeometryReader { geometry in
            let height = min(404, max(100, geometry.size.height - 24))
            let track = max(1, height - 110)
            let ratio = dragRatio ?? scale.ratio(for: current)
            let day = scale.nearest(to: ratio) ?? current
            ZStack {
                Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay { Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5) }
                    .frame(width: expanded ? 56 : 22, height: expanded ? height : 48)
                    .shadow(color: .black.opacity(0.18), radius: 7, y: 2)
                    .allowsHitTesting(false)
                if expanded {
                    VStack(spacing: 0) {
                        Button { state.hide() } label: {
                            Image(systemName: "xmark").frame(width: 56, height: 44).contentShape(Rectangle())
                        }
                        .foregroundStyle(NativeTheme.secondaryText)
                        .accessibilityLabel("收起日期轴").accessibilityIdentifier("timeline-rail-close")
                        Spacer(minLength: 0)
                        Button { state.pin() } label: {
                            Image(systemName: pinned ? "pin.fill" : "pin")
                                .rotationEffect(.degrees(pinned ? 0 : 25))
                                .frame(width: 56, height: 44).contentShape(Rectangle())
                        }
                        .foregroundStyle(pinned ? NativeTheme.accent : NativeTheme.secondaryText)
                        .accessibilityLabel(pinned ? "取消固定日期轴" : "保持日期轴展开")
                        .accessibilityIdentifier("timeline-rail-pin")
                    }
                    .font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
                }
                control(day: day, ratio: ratio, track: track, height: height)
            }
            .frame(width: 56, height: height)
            .coordinateSpace(name: "date-rail")
            .padding(.leading, right ? 0 : 20).padding(.trailing, right ? 9 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .trailing : .leading)
            .onAppear { rebuild(track) }
            .onChange(of: days) { _ in rebuild(track) }
            .onChange(of: track) { length in rebuild(length) }
        }
        .onDisappear { if dragRatio != nil { hold(false) } }
    }

    private func rebuild(_ track: CGFloat) {
        ticks = scale.markers(height: track, spacing: 10)
        labels = scale.labels(height: track)
    }

    private func control(day: String, ratio: Double, track: CGFloat, height: CGFloat) -> some View {
        let y = 11 + ratio * track
        let x: CGFloat = right ? 44 : 12
        return ZStack {
            if expanded {
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.secondary.opacity(0.25))
                        .frame(width: 1.5, height: track).position(x: x, y: 11 + track / 2)
                    ForEach(ticks, id: \.self) { tick in
                        Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 5, height: 1)
                            .position(x: x + (right ? -2 : 2), y: 11 + track * scale.ratio(for: tick))
                    }
                    ForEach(labels) { marker in
                        let active = day.hasPrefix(marker.prefix)
                        Text(marker.title)
                            .font(.system(size: 12, weight: active ? .bold : .medium)).monospacedDigit()
                            .foregroundStyle(active ? NativeTheme.accent : NativeTheme.secondaryText)
                            .position(x: right ? 20 : 36, y: 11 + marker.position * track)
                    }
                    Capsule().fill(NativeTheme.accent)
                        .frame(width: dragging ? 18 : 15, height: dragging ? 30 : 25)
                        .overlay {
                            Image(systemName: "line.3.horizontal").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(NativeTheme.onAccent)
                        }
                        .position(x: x, y: y)
                }
                .allowsHitTesting(false)
            } else {
                Image(systemName: "line.3.horizontal").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(NativeTheme.accent)
            }
        }
        .frame(width: 56, height: expanded ? height - 88 : 56)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("date-rail"))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                if dragRatio == nil {
                    state.pause()
                    hold(true)
                    feedback.prepare()
                }
                let next = min(1, max(0, (value.location.y - 55) / track))
                if !reduceMotion, let before = dragRatio,
                   scale.nearest(to: before)?.prefix(7) != scale.nearest(to: next)?.prefix(7) {
                    feedback.selectionChanged()
                }
                dragRatio = next
            }
            .onEnded { value in
                let target = scale.nearest(to: min(1, max(0, (value.location.y - 55) / track)))
                dragRatio = nil
                hold(false)
                if !state.expanded { state.toggle() }
                if let target { commit(target) }
            }
            .exclusively(before: SpatialTapGesture(coordinateSpace: .named("date-rail")).onEnded { tap in
                guard state.expanded else { state.toggle(); return }
                let point = tap.location.y - 55
                let nearLabel = right ? tap.location.x < 34 : tap.location.x > 22
                if nearLabel, let label = labels.min(by: { abs($0.position * track - point) < abs($1.position * track - point) }),
                   abs(label.position * track - point) <= 22 {
                    commit(label.id)
                } else if let target = scale.nearest(to: point / track) {
                    commit(target)
                }
            }))
        .onChange(of: dragging) { active in
            if !active && dragRatio != nil {
                dragRatio = nil
                hold(false)
                state.scheduleFold()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(expanded ? "拖动时间轴定位日期" : "展开悬浮日期轴")
        .accessibilityIdentifier(expanded ? "timeline-rail" : "timeline-rail-handle")
        .accessibilityValue(day)
        .accessibilityHint("上下调整日期，松手后跳转")
        .accessibilityAction { if !state.expanded { state.toggle() } }
        .accessibilityAdjustableAction { direction in
            guard let index = scale.days.firstIndex(of: day) else { return }
            let next = index + (direction == .increment ? 1 : -1)
            if scale.days.indices.contains(next) { commit(scale.days[next]) }
        }
        .overlay(alignment: right ? .topTrailing : .topLeading) {
            if expanded && (dragRatio != nil || state.showingDate) {
                NativeRailDateBubble(store: store, day: day)
                    .fixedSize()
                    .offset(x: right ? -66 : 66, y: y - 29)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func commit(_ day: String) {
        state.pause()
        select(day)
        state.scheduleFold()
    }
}

private struct NativeRailDateBubble: View {
    let store: NativeTimelineStore
    let day: String
    @State private var settledDay = ""

    var body: some View {
        let items = store.groupedItems[day] ?? []
        let date = NativeDay.date(day)
        let locale = Locale(identifier: "zh_CN")
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(NativeTheme.accent.opacity(0.10))
                if settledDay == day, let item = items.first(where: { $0.kind == "media" }),
                   let fileID = item.thumbnail_file_id ?? item.primary?.id {
                    NativeMediaImage(session: store.session, mediaID: item.id, fileID: fileID,
                                     contentMode: .fill, showsStatus: false)
                } else {
                    Image(systemName: "calendar").foregroundStyle(NativeTheme.accent)
                }
            }.frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(date?.formatted(.dateTime.year().month().day().locale(locale)) ?? day)
                    .font(.subheadline.bold()).monospacedDigit()
                Text((date?.formatted(.dateTime.weekday(.abbreviated).locale(locale)) ?? "") +
                     (items.isEmpty ? "" : " · 已加载 \(items.count) 项"))
                    .font(.caption).foregroundStyle(NativeTheme.secondaryText)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.leading, 8).padding(.trailing, 12).frame(height: 58)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .task(id: day) {
            // Do not start a thumbnail request for every date crossed by a fast drag.
            try? await Task.sleep(nanoseconds: 150_000_000)
            if !Task.isCancelled { settledDay = day }
        }
    }
}

struct NativeTimelineLayout: Equatable {
    var days: [String: CGRect] = [:]
    var rows: [String: CGRect] = [:]
    var height: CGFloat = 0
    var firstItem: String?
}

struct NativeTimelineDayPositions: PreferenceKey {
    static var defaultValue = NativeTimelineLayout()
    static func reduce(value: inout NativeTimelineLayout, nextValue: () -> NativeTimelineLayout) {
        let next = nextValue()
        value.days.merge(next.days) { _, next in next }
        value.rows.merge(next.rows) { _, next in next }
        value.height = max(value.height, next.height)
        if let firstItem = next.firstItem { value.firstItem = firstItem }
    }
}

struct NativeTimelineSelectionFrames: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// Geometry and UIKit references do not drive SwiftUI rendering on every scroll tick.
final class NativeTimelineViewport {
    weak var scroll: UIScrollView?
    var layout = NativeTimelineLayout()
    var cardAnchorDay: String?
    var selectionFrames: [Int: CGRect] = [:]
    var swipe: NativeTimelineSwipeRange?
}

struct NativeTimelineScrollReader: UIViewRepresentable {
    struct SwipeSelection {
        let canStart: (CGPoint) -> Bool
        let begin: (CGPoint) -> Void
        let move: (CGPoint) -> Void
        let finish: (Bool) -> Void
    }

    let refresh: () async -> Void
    let pullToRefreshEnabled: Bool
    let resolve: (UIScrollView) -> Void
    let didScroll: (UIScrollView) -> Void
    var swipeSelection: SwipeSelection? = nil

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let refreshControl = UIRefreshControl()
        var refresh: () async -> Void
        var refreshTask: Task<Void, Never>?
        var pullToRefreshEnabled = true
        weak var scroll: UIScrollView?
        var layoutObservation: NSKeyValueObservation?
        var scrollObservation: NSKeyValueObservation?
        var scrollUpdateQueued = false
        var resolve: (UIScrollView) -> Void
        var didScroll: (UIScrollView) -> Void
        private var swipeSelection: SwipeSelection?
        private weak var content: UIView?
        private var swipeStart: CGPoint?
        private var edgeScroll: CADisplayLink?
        private lazy var selectionPan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(swipe(_:)))
            pan.maximumNumberOfTouches = 1
            pan.isEnabled = false
            pan.delegate = self
            return pan
        }()

        init(refresh: @escaping () async -> Void, resolve: @escaping (UIScrollView) -> Void, didScroll: @escaping (UIScrollView) -> Void) {
            self.refresh = refresh
            self.resolve = resolve
            self.didScroll = didScroll
            super.init()
            refreshControl.addTarget(self, action: #selector(refreshRequested), for: .valueChanged)
        }
        @objc private func refreshRequested() {
            guard pullToRefreshEnabled, refreshTask == nil else { return }
            refreshTask = Task { @MainActor in
                await refresh()
                refreshControl.endRefreshing()
                refreshTask = nil
            }
        }

        func updateSwipeSelection(_ selection: SwipeSelection?, content: UIView) {
            self.content = content
            swipeSelection = selection
            let enabled = selection != nil
            if selectionPan.isEnabled != enabled { selectionPan.isEnabled = enabled }
            if selection == nil { stopEdgeScroll() }
        }

        func attachSwipe(to scroll: UIScrollView) {
            selectionPan.view?.removeGestureRecognizer(selectionPan)
            scroll.addGestureRecognizer(selectionPan)
            scroll.panGestureRecognizer.require(toFail: selectionPan)
        }

        func detachSwipe() {
            swipeSelection = nil
            selectionPan.view?.removeGestureRecognizer(selectionPan)
            stopEdgeScroll()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let selection = swipeSelection, let content else { return false }
            let point = touch.location(in: content)
            guard selection.canStart(point) else { return false }
            swipeStart = point
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let swipeStart, let content else { return false }
            let location = selectionPan.location(in: content)
            return abs(location.x - swipeStart.x) > abs(location.y - swipeStart.y)
        }

        @objc private func swipe(_ pan: UIPanGestureRecognizer) {
            guard let selection = swipeSelection, let content else { return }
            let point = pan.location(in: content)
            switch pan.state {
            case .began:
                guard let swipeStart else { return }
                selection.begin(swipeStart)
                selection.move(point)
                let link = CADisplayLink(target: self, selector: #selector(scrollAtEdge(_:)))
                link.add(to: .main, forMode: .common)
                edgeScroll = link
            case .changed:
                selection.move(point)
            case .ended:
                stopEdgeScroll()
                selection.move(point)
                selection.finish(false)
            case .cancelled, .failed:
                stopEdgeScroll()
                selection.finish(true)
            default: break
            }
        }

        @objc private func scrollAtEdge(_ link: CADisplayLink) {
            guard let scroll, let content, let selection = swipeSelection else { return }
            let y = selectionPan.location(in: scroll).y
            let insets = scroll.adjustedContentInset
            let top = scroll.bounds.minY + insets.top
            let bottom = scroll.bounds.maxY - insets.bottom
            let edge = min(52, max(1, (bottom - top) / 4))
            let speed = (max(0, min(1, (y - bottom + edge) / edge))
                         - max(0, min(1, (top + edge - y) / edge))) * 500
            let minimum = -insets.top
            let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + insets.bottom)
            let offset = min(maximum, max(minimum, scroll.contentOffset.y + speed * (link.targetTimestamp - link.timestamp)))
            guard speed != 0, offset != scroll.contentOffset.y else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
            selection.move(selectionPan.location(in: content))
        }

        private func stopEdgeScroll() {
            edgeScroll?.invalidate()
            edgeScroll = nil
        }
    }
    final class Probe: UIView {
        var attach: ((UIView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { attach?(self) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(refresh: refresh, resolve: resolve, didScroll: didScroll) }
    func makeUIView(context: Context) -> UIView {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        (view as? Probe)?.attach = nil
        coordinator.detachSwipe()
        coordinator.refreshTask?.cancel()
        if coordinator.scroll?.refreshControl === coordinator.refreshControl {
            coordinator.scroll?.refreshControl = nil
        }
        coordinator.layoutObservation = nil
        coordinator.scrollObservation = nil
    }
    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.refresh = refresh
        coordinator.pullToRefreshEnabled = pullToRefreshEnabled
        coordinator.resolve = resolve
        coordinator.didScroll = didScroll
        coordinator.updateSwipeSelection(swipeSelection, content: view)
        let attach: (UIView) -> Void = { [weak coordinator] view in
            DispatchQueue.main.async { [weak view, weak coordinator] in
                guard let coordinator, let view = view as? Probe, view.attach != nil else { return }
                var ancestor = view.superview
                while let parent = ancestor {
                    if let scroll = parent as? UIScrollView {
                        if coordinator.pullToRefreshEnabled, scroll.refreshControl !== coordinator.refreshControl {
                            scroll.refreshControl = coordinator.refreshControl
                        } else if !coordinator.pullToRefreshEnabled, scroll.refreshControl === coordinator.refreshControl,
                                  coordinator.refreshTask == nil {
                            scroll.refreshControl = nil
                        }
                        guard coordinator.scroll !== scroll else { return }
                        coordinator.scroll = scroll
                        coordinator.attachSwipe(to: scroll)
                        scroll.alwaysBounceVertical = true
                        coordinator.layoutObservation = scroll.observe(\.contentSize, options: [.new]) { [weak coordinator] scroll, _ in
                            DispatchQueue.main.async { coordinator?.resolve(scroll) }
                        }
                        coordinator.scrollObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak coordinator] scroll, _ in
                            guard let coordinator, !coordinator.scrollUpdateQueued else { return }
                            coordinator.scrollUpdateQueued = true
                            DispatchQueue.main.async { [weak coordinator] in
                                guard let coordinator else { return }
                                coordinator.scrollUpdateQueued = false
                                coordinator.didScroll(scroll)
                            }
                        }
                        coordinator.resolve(scroll)
                        return
                    }
                    ancestor = parent.superview
                }
            }
        }
        (view as? Probe)?.attach = attach
        attach(view)
    }
}
