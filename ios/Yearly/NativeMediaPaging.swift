import AVKit
import SwiftUI
import UIKit

// Resize the existing pager so changing the chrome never replaces the playing item.
struct NativePreviewFullScreen: ViewModifier {
    @Binding var isFullScreen: Bool
    var available = true

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.container, edges: isFullScreen ? .all : [])
            .overlay(alignment: .topTrailing) {
                if isFullScreen {
                    Button { isFullScreen = false } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(.black.opacity(0.55), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("退出全屏")
                    .accessibilityIdentifier("media-exit-fullscreen")
                    .padding(.top, 6).padding(.trailing, 12)
                }
            }
            .statusBarHidden(isFullScreen)
            .persistentSystemOverlays(isFullScreen ? .hidden : .automatic)
            .toolbar(isFullScreen ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                if available && !isFullScreen {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") { isFullScreen = true }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("media-fullscreen")
                    }
                }
            }
            .onChange(of: available) { if !$0 { isFullScreen = false } }
    }
}

struct NativePreviewVideo: UIViewControllerRepresentable {
    let player: AVPlayer
    let showsControls: Bool
    let loopVideo: Bool
    @Binding var systemFullScreen: Bool
    var onFirstFrame: (AVPlayer) -> Void = { _ in }
    @Environment(\.scenePhase) private var scenePhase

    // AVKit presents above the preview. SwiftUI can disappear and cancel its tasks
    // while the same player is still visible in the system full-screen controller.
    @MainActor final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        var readiness: NSKeyValueObservation?
        private let fullScreen: Binding<Bool>
        private weak var observed: AVPlayer?
        private var loop: Task<Void, Never>?

        init(fullScreen: Binding<Bool>) { self.fullScreen = fullScreen }

        func observeLoop(_ player: AVPlayer?) {
            guard observed !== player else { return }
            loop?.cancel()
            observed = player
            loop = player.map { value in Task { await NativeVideoLoop.observe(value) } }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
            fullScreen.wrappedValue = true
            coordinator.animate(alongsideTransition: nil) { [weak self] transition in
                if transition.isCancelled { self?.fullScreen.wrappedValue = false }
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
            // A swipe to dismiss AVKit can pause a playing video during the transition.
            let rate = playerViewController.player?.rate ?? 0
            coordinator.animate(alongsideTransition: nil) { [weak self, weak playerViewController] transition in
                self?.fullScreen.wrappedValue = transition.isCancelled
                guard !transition.isCancelled, rate > 0, let player = playerViewController?.player,
                      self?.observed === player, player.rate == 0, let item = player.currentItem,
                      item.currentTime() < item.duration else { return }
                player.rate = rate
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(fullScreen: $systemFullScreen) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = context.coordinator
        controller.videoGravity = .resizeAspect
        controller.showsPlaybackControls = showsControls
        controller.allowsPictureInPicturePlayback = showsControls
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.observeLoop(loopVideo && scenePhase == .active ? player : nil)
        guard controller.player !== player else { return }
        context.coordinator.readiness?.invalidate()
        controller.player = player
        context.coordinator.readiness = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            guard change.newValue == true else { return }
            Task { @MainActor in
                guard controller.player === player, controller.isReadyForDisplay else { return }
                onFirstFrame(player)
            }
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.observeLoop(nil)
        coordinator.readiness?.invalidate()
        controller.delegate = nil
        controller.player = nil
    }
}

struct NativePreviewPosition {
    var uploadDay: String? = nil
    var withinDay: String? = nil
    let overall: String
}

struct NativePreviewControls<Caption: View>: View {
    let previous: (() -> Void)?
    let next: (() -> Void)?
    @ViewBuilder let caption: () -> Caption

    var body: some View {
        HStack(spacing: 16) {
            Button { previous?() } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("上一项").disabled(previous == nil)
            caption().monospacedDigit()
            Button { next?() } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("下一项").disabled(next == nil)
        }
        .foregroundStyle(.white)
    }
}

struct NativePreviewPager<Item: Identifiable, Content: View>: UIViewControllerRepresentable {
    let item: Item
    let previousItem: Item?
    let nextItem: Item?
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let swipeEnabled: Bool
    var onDragChanged: ((Bool) -> Void)? = nil
    @ViewBuilder let content: (Item, Bool) -> Content

    private static var spacing: CGFloat { 12 }

    private var window: Window {
        let items = [previousItem, item, nextItem].compactMap { $0 }
        return Window(items: items, activeIndex: previousItem == nil ? 0 : 1)
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(pager: self, environment: context.environment)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(pager: self, environment: context.environment)
    }

    private struct Window {
        let items: [Item]
        let activeIndex: Int
        var activeID: Item.ID { items[activeIndex].id }
    }

    private struct Strip: View {
        let window: Window
        let environment: EnvironmentValues
        let content: (Item, Bool) -> Content

        var body: some View {
            GeometryReader { geometry in
                let stride = (geometry.size.width + NativePreviewPager.spacing) / CGFloat(window.items.count)
                let width = max(0, stride - NativePreviewPager.spacing)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(window.items.enumerated()), id: \.element.id) { index, item in
                        let active = index == window.activeIndex
                        content(item, active)
                            .frame(width: width, height: geometry.size.height)
                            .clipped()
                            .allowsHitTesting(active)
                            .accessibilityHidden(!active)
                            .offset(x: CGFloat(index) * stride)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .ignoresSafeArea()
            .environment(\.self, environment)
        }
    }

    final class Controller: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private enum Motion {
            case dragging
            case swipe(target: CGFloat)
            case selection(Item.ID)
        }

        private let scroll = NativePreviewScrollView()
        private let host: UIHostingController<Strip>
        private lazy var reducedMotionPan = UIPanGestureRecognizer(target: self, action: #selector(reducedMotionSwipe(_:)))
        private var pager: NativePreviewPager
        private var environment: EnvironmentValues
        private var window: Window
        private var windowStart = 0
        private var motion: Motion?
        private var stride: CGFloat { scroll.bounds.width + NativePreviewPager.spacing }
        private var restingOffset: CGFloat { offset(for: window.activeIndex) }

        init(pager: NativePreviewPager, environment: EnvironmentValues) {
            self.pager = pager
            self.environment = environment
            window = pager.window
            host = UIHostingController(rootView: Strip(window: pager.window, environment: environment, content: pager.content))
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            view.clipsToBounds = true
            scroll.backgroundColor = .black
            scroll.delegate = self
            scroll.decelerationRate = .fast
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.showsHorizontalScrollIndicator = false
            scroll.showsVerticalScrollIndicator = false
            scroll.alwaysBounceHorizontal = true
            scroll.delaysContentTouches = false
            scroll.panGestureRecognizer.maximumNumberOfTouches = 1
            scroll.accessibilityTurn = { [weak self] direction in
                guard let self, self.pager.swipeEnabled else { return false }
                return self.move(direction == .left ? 1 : -1)
            }
            view.addSubview(scroll)
            addChild(host)
            if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
            host.view.backgroundColor = .black
            scroll.addSubview(host.view)
            host.didMove(toParent: self)
            reducedMotionPan.maximumNumberOfTouches = 1
            reducedMotionPan.delegate = self
            view.addGestureRecognizer(reducedMotionPan)
            configureGestures()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let widthChanged = scroll.bounds.width != view.bounds.width
            if widthChanged, !scroll.isDragging, motion != nil {
                replaceWindow(with: pager.window)
            } else {
                layoutPages(recenter: widthChanged)
            }
        }

        func update(pager: NativePreviewPager, environment: EnvironmentValues) {
            self.pager = pager
            self.environment = environment
            guard isViewLoaded else { return }
            configureGestures()
            updateSelection()
        }

        private func configureGestures() {
            let reduceMotion = environment.accessibilityReduceMotion
            let scrollEnabled = pager.swipeEnabled && !reduceMotion
            if scroll.isScrollEnabled != scrollEnabled {
                scroll.isScrollEnabled = scrollEnabled
                if !scrollEnabled {
                    motion = nil
                    if let changed = pager.onDragChanged { DispatchQueue.main.async { changed(false) } }
                    scroll.setContentOffset(CGPoint(x: restingOffset, y: 0), animated: false)
                }
            }
            reducedMotionPan.isEnabled = pager.swipeEnabled && reduceMotion
        }

        private func updateSelection() {
            // UIKit moves the existing views without rebuilding them during either drag or deceleration.
            if scroll.isDragging || scroll.isDecelerating { return }
            switch motion {
            case .dragging, .swipe: return
            case .selection(let target) where target == pager.item.id: return
            default: break
            }
            let nextWindow = pager.window
            if window.activeID == nextWindow.activeID,
               windowStart == 0,
               window.items.map(\.id) == nextWindow.items.map(\.id) {
                window = nextWindow
                refreshStrip()
                return
            }
            guard window.activeID != nextWindow.activeID, !environment.accessibilityReduceMotion,
                  scroll.bounds.width > 0 else {
                replaceWindow(with: nextWindow)
                return
            }
            if !window.items.contains(where: { $0.id == nextWindow.activeID }),
               let outgoing = nextWindow.items.firstIndex(where: { $0.id == window.activeID }) {
                replaceWindow(with: Window(items: nextWindow.items, activeIndex: outgoing))
            }
            guard let index = window.items.firstIndex(where: { $0.id == nextWindow.activeID }) else {
                replaceWindow(with: nextWindow)
                return
            }
            let target = offset(for: index)
            if abs(scroll.contentOffset.x - target) <= 1 {
                replaceWindow(with: nextWindow)
            } else {
                motion = .selection(nextWindow.activeID)
                scroll.setContentOffset(CGPoint(x: target, y: 0), animated: true)
            }
        }

        private func refreshStrip() {
            host.rootView = Strip(window: window, environment: environment, content: pager.content)
        }

        private func replaceWindow(with window: Window, preservingPosition: Bool = false) {
            let previousIndex = preservingPosition ? self.window.items.firstIndex { $0.id == window.activeID } : nil
            // Keep shared pages at their existing coordinates while UIKit owns the drag offset.
            windowStart = previousIndex.map { windowStart + $0 - window.activeIndex } ?? 0
            motion = nil
            self.window = window
            UIView.performWithoutAnimation {
                refreshStrip()
                layoutPages(recenter: previousIndex == nil)
                host.view.layoutIfNeeded()
            }
        }

        private func offset(for index: Int) -> CGFloat { CGFloat(windowStart + index) * stride }

        private func layoutPages(recenter: Bool) {
            scroll.frame = view.bounds
            let leading = offset(for: 0)
            let size = CGSize(width: CGFloat(window.items.count) * stride - NativePreviewPager.spacing,
                              height: scroll.bounds.height)
            let trailing = leading + size.width
            host.view.frame = CGRect(origin: CGPoint(x: leading, y: 0), size: size)
            scroll.contentSize = CGSize(width: max(0, trailing), height: size.height)
            let insets = UIEdgeInsets(top: 0, left: -leading, bottom: 0, right: min(0, trailing))
            if scroll.contentInset != insets { scroll.contentInset = insets }
            if recenter { scroll.setContentOffset(CGPoint(x: restingOffset, y: 0), animated: false) }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            let nextWindow = pager.window
            if window.activeID != nextWindow.activeID || window.items.map(\.id) != nextWindow.items.map(\.id) {
                replaceWindow(with: nextWindow, preservingPosition: true)
            }
            motion = .dragging
            pager.onDragChanged?(true)
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard case .dragging = motion else {
                // A touch interrupting deceleration can end the previous drag again.
                if case .swipe(let target) = motion { targetContentOffset.pointee.x = target }
                return
            }
            let translation = scroll.panGestureRecognizer.translation(in: view)
            let step = horizontalPreviewPan(translation) ? turnStep(translation: -translation.x, velocity: velocity.x * 1000) : 0
            let index = window.activeIndex + step
            let target = window.items.indices.contains(index) ? offset(for: index) : restingOffset
            motion = .swipe(target: target)
            targetContentOffset.pointee = CGPoint(x: target, y: 0)
            // A new drag can interrupt deceleration. Commit this turn before it starts.
            move(step)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !decelerate, case .swipe(let target) = motion else { return }
            if abs(scroll.contentOffset.x - target) > 1 {
                scroll.setContentOffset(CGPoint(x: target, y: 0), animated: true)
            } else {
                finishMotion()
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishMotion() }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { finishMotion() }

        private func finishMotion() {
            switch motion {
            case .dragging, nil: return
            default: break
            }
            motion = nil
            updateSelection()
            pager.onDragChanged?(false)
        }

        private func turnStep(translation: CGFloat, velocity: CGFloat) -> Int {
            let threshold = min(stride * 0.22, 120)
            let direction = translation < 0 ? -1 : 1
            guard abs(translation) >= threshold || (abs(translation) >= 24 && velocity * CGFloat(direction) > 550) else {
                return 0
            }
            let action = direction < 0 ? pager.previous : pager.next
            return action == nil ? 0 : direction
        }

        @discardableResult
        private func move(_ step: Int) -> Bool {
            guard step != 0, let action = step < 0 ? pager.previous : pager.next else { return false }
            action()
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            horizontalPreviewPan(reducedMotionPan.velocity(in: view))
        }

        @objc private func reducedMotionSwipe(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended else { return }
            move(turnStep(translation: -pan.translation(in: view).x, velocity: -pan.velocity(in: view).x))
        }
    }
}

private func horizontalPreviewPan(_ velocity: CGPoint) -> Bool {
    abs(velocity.x) > abs(velocity.y) * 1.25
}

private final class NativePreviewScrollView: UIScrollView {
    var accessibilityTurn: ((UIAccessibilityScrollDirection) -> Bool)?

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let velocity = panGestureRecognizer.velocity(in: self)
            // UIKit can start a new pan at touch-down while the scroll view is decelerating.
            if velocity != .zero, !horizontalPreviewPan(velocity) { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .left || direction == .right else { return super.accessibilityScroll(direction) }
        return accessibilityTurn?(direction) ?? false
    }
}

struct NativeMediaCollection: View {
    let session: NativeSession
    let initial: NativeTimelineItem
    let items: [NativeTimelineItem]
    let profiles: [UploadProfile]
    let onSaved: () -> Void
    let onDeleted: (NativeTimelineItem) -> Void
    var onArchiveMoved: ((NativeTimelineItem) -> Void)? = nil
    var initialPlaybackSeconds: Double? = nil
    var restore: ((NativeTimelineItem) async throws -> Void)? = nil
    var onPage: ((NativeTimelineItem) -> Void)? = nil
    var onViewed: ((NativeTimelineItem) -> Void)? = nil
    @State private var selection: NativeTimelineItem?

    var body: some View {
        let selected = selection ?? initial
        let index = items.firstIndex { $0.id == selected.id }
        let item = index.map { items[$0] } ?? selected
        let previous = index.flatMap { $0 > 0 ? items[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < items.count ? items[$0 + 1] : nil }
        NativeMediaDetail(session: session, initial: item, profiles: profiles,
                          pagePosition: index.flatMap { items.count > 1 ? NativePreviewPosition(overall: "\($0 + 1) / \(items.count)") : nil },
                          previous: previous.map { page in { selection = page } },
                          next: next.map { page in { selection = page } },
                          onSaved: onSaved, onDeleted: { onDeleted(item) }, offersArchive: restore == nil,
                          onArchiveMoved: onArchiveMoved,
                          initialPlaybackSeconds: item.id == initial.id ? initialPlaybackSeconds : nil,
                          restoreFromTrash: restore.map { action in { try await action(item) } },
                          previousItem: previous, nextItem: next, onViewed: onViewed)
            // Keep paging independent of image decoding and playback.
            .task(id: item.id) { onPage?(item) }
    }
}
