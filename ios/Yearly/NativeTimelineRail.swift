import SwiftUI

struct NativeTimelineRail: View {
    let days: [String]
    let current: String
    var disabled = false
    let hold: (Bool) -> Void
    let scrub: (String) -> Void
    let select: (String) -> Void
    @State private var dragRatio: CGFloat?
    @GestureState private var dragging = false
    @State private var scale = NativeTimelineScale(days: [])
    @State private var markers: [String] = []

    private var currentIndex: Int { days.firstIndex(of: current) ?? 0 }

    var body: some View {
        if let first = days.first {
            let ratio = dragRatio ?? scale.ratio(for: current)
            let day = scale.nearest(to: ratio) ?? first
            VStack(spacing: 12) {
                Text(day.prefix(4))
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(NativeTheme.accent)
                    .frame(width: 44, height: 24)
                    .background(NativeTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("timeline-rail-year")
                GeometryReader { geometry in
                    let trackHeight = max(0, geometry.size.height - 32)
                    let currentY = 16 + ratio * trackHeight
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(Color.secondary.opacity(0.20))
                            .frame(width: 1.5, height: trackHeight)
                            .position(x: 39, y: geometry.size.height / 2)
                        ForEach(Array(markers.enumerated()), id: \.element) { index, marker in
                            let markerY = 16 + scale.ratio(for: marker) * trackHeight
                            Circle().fill(NativeTheme.accent.opacity(0.55)).frame(width: 5, height: 5)
                                .position(x: 39, y: markerY)
                            if abs(markerY - currentY) > 26 {
                                VStack(spacing: 2) {
                                    if index == 0 || marker.prefix(4) != markers[index - 1].prefix(4) {
                                        Text(marker.prefix(4)).font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(Color.primary)
                                    }
                                    Text(marker.dropFirst(5).replacingOccurrences(of: "-", with: "."))
                                        .font(.system(size: 9)).foregroundStyle(NativeTheme.secondaryText)
                                }
                                .monospacedDigit().frame(width: 32, alignment: .trailing)
                                .position(x: 16, y: markerY)
                            }
                        }
                        Circle().fill(NativeTheme.accent.opacity(0.14)).frame(width: 18, height: 18)
                            .position(x: 39, y: currentY)
                        Circle().fill(NativeTheme.accent).frame(width: 9, height: 9)
                            .position(x: 39, y: currentY)
                        Text(day.dropFirst(5).replacingOccurrences(of: "-", with: "."))
                            .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(NativeTheme.accent).frame(width: 34, height: 22)
                            .background(NativeTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                            .position(x: 17, y: currentY)
                    }
                    .frame(width: 44, height: geometry.size.height)
                    .overlay(alignment: .topLeading) {
                        if dragRatio != nil {
                            let badgeHeight: CGFloat = 32
                            let top = min(max(0, currentY - badgeHeight - 12),
                                          max(0, geometry.size.height - badgeHeight))
                            Text(day.replacingOccurrences(of: "-", with: "."))
                                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, 12).frame(height: badgeHeight)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                                .fixedSize()
                                .padding(.leading, geometry.size.width + 16)
                                .offset(y: top)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 6)
                        .updating($dragging) { _, dragging, _ in dragging = true }
                        .onChanged { value in
                            if dragRatio == nil { hold(true) }
                            let valueRatio = min(1, max(0, (value.location.y - 16) / max(1, trackHeight)))
                            dragRatio = valueRatio
                            if let day = scale.nearest(to: valueRatio) { scrub(day) }
                        }
                        .exclusively(before: SpatialTapGesture()
                            .onEnded { value in
                                let ratio = min(1, max(0, (value.location.y - 16) / max(1, trackHeight)))
                                if let nearest = markers.min(by: { abs(scale.ratio(for: $0) - ratio) < abs(scale.ratio(for: $1) - ratio) }) {
                                    select(nearest)
                                }
                            }))
                    .onChange(of: dragging) { active in
                        if !active {
                            dragRatio = nil
                            hold(false)
                        }
                    }
                    .allowsHitTesting(!disabled)
                    .onAppear {
                        scale = NativeTimelineScale(days: days)
                        markers = scale.markers(height: trackHeight)
                    }
                    .onChange(of: days) { days in
                        scale = NativeTimelineScale(days: days)
                        markers = scale.markers(height: trackHeight)
                    }
                    .onChange(of: trackHeight) { height in markers = scale.markers(height: height) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("拖动时间轴定位日期")
                .accessibilityValue(day)
                .accessibilityHint("拖动连续浏览，点击跳到日期节点")
                .accessibilityAdjustableAction { direction in
                    guard !disabled else { return }
                    let next = direction == .increment ? currentIndex + 1 : currentIndex - 1
                    select(days[min(days.count - 1, max(0, next))])
                }
            }
            .frame(width: 44).padding(.vertical, 8)
            .transaction { $0.animation = nil }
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
        let attach: (UIView) -> Void = { view in
            DispatchQueue.main.async { [weak view] in
                guard let view = view as? Probe, view.attach != nil else { return }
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
