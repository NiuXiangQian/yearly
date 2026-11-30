import SwiftUI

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
            caption().monospacedDigit().accessibilityElement(children: .combine)
            Button { next?() } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("下一项").disabled(next == nil)
        }
        .foregroundStyle(.white)
    }
}

struct NativePreviewPager<Item: Identifiable, Content: View>: View {
    private struct Page: Identifiable {
        let item: Item
        let step: CGFloat
        var id: Item.ID { item.id }
    }

    let item: Item
    let previousItem: Item?
    let nextItem: Item?
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let swipeEnabled: Bool
    @ViewBuilder let content: (Item, Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pages: [Page] {
        [previousItem.map { Page(item: $0, step: -1) }, Page(item: item, step: 0),
         nextItem.map { Page(item: $0, step: 1) }].compactMap { $0 }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let stride = size.width + 12
            ZStack {
                // Keep the visible and adjacent images mounted as their positions change.
                ForEach(pages) { page in
                    let active = page.id == item.id
                    content(page.item, active)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .offset(x: page.step * stride)
                        .animation(reduceMotion ? nil : NativePreviewSwipe.snapAnimation, value: page.step)
                        // A new neighbor starts offscreen as the strip moves back to center.
                        .transition(.asymmetric(insertion: .offset(x: page.step * stride), removal: .identity))
                }
            }
            .frame(width: size.width, height: size.height)
            .modifier(NativePreviewSwipe(stride: stride, hasPreviousPage: previousItem != nil,
                                         hasNextPage: nextItem != nil, previous: previous, next: next,
                                         enabled: swipeEnabled))
        }
    }
}

// The drag updates one transform. Building the media pages does not depend on the finger position.
private struct NativePreviewSwipe: ViewModifier {
    static let snapAnimation = Animation.spring(response: 0.23, dampingFraction: 0.94)

    let stride: CGFloat
    let hasPreviousPage: Bool
    let hasNextPage: Bool
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragging = false
    @State private var horizontal: Bool?
    @State private var displacement: CGFloat = 0

    func body(content: Content) -> some View {
        ZStack {
            Color.black
            content.offset(x: displacement)
        }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(swipe, including: enabled ? .all : .subviews)
        .onChange(of: dragging) { if !$0, horizontal != nil { settle() } }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                let x = value.translation.width
                if horizontal == nil { horizontal = abs(x) > abs(value.translation.height) * 1.25 }
                guard horizontal == true, !reduceMotion else { return }
                if x > 0 ? hasPreviousPage : hasNextPage {
                    displacement = max(-stride, min(x, stride))
                } else {
                    displacement = x * 0.28 / (1 + abs(x) / stride)
                }
            }
            .onEnded { value in
                let x = value.translation.width
                let direction: CGFloat = x < 0 ? -1 : 1
                let threshold = stride * 0.23
                let projected = value.predictedEndTranslation.width * direction
                let turnsPage = horizontal == true && (abs(x) >= threshold || (abs(x) >= 24 && projected >= threshold))
                settle(turnsPage ? (x < 0 ? next : previous) : nil)
            }
    }

    private func settle(_ move: (() -> Void)? = nil) {
        horizontal = nil
        withAnimation(reduceMotion ? nil : Self.snapAnimation) {
            displacement = 0
            move?()
        }
    }
}

struct NativeMediaCollection: View {
    let session: NativeSession
    let initial: NativeTimelineItem
    let items: [NativeTimelineItem]
    let profiles: [UploadProfile]
    let onSaved: () -> Void
    let onDeleted: (NativeTimelineItem) -> Void
    var onLocate: ((NativeTimelineItem) -> Void)? = nil
    var onArchiveMoved: ((NativeTimelineItem) -> Void)? = nil
    var initialPlaybackSeconds: Double? = nil
    var restore: ((NativeTimelineItem) async throws -> Void)? = nil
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
                          onSaved: onSaved, onDeleted: { onDeleted(item) }, onLocate: onLocate,
                          onArchiveMoved: onArchiveMoved,
                          initialPlaybackSeconds: item.id == initial.id ? initialPlaybackSeconds : nil,
                          restoreFromTrash: restore.map { action in { try await action(item) } },
                          previousItem: previous, nextItem: next)
    }
}
