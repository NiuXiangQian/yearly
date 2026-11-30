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
    @GestureState private var dragging = false
    @State private var horizontal: Bool?
    @State private var displacement: CGFloat = 0

    private var pages: [Page] {
        [previousItem.map { Page(item: $0, step: -1) }, Page(item: item, step: 0),
         nextItem.map { Page(item: $0, step: 1) }].compactMap { $0 }
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let stride = size.width + 12
            ZStack {
                Color.black
                // Keep the visible and adjacent images mounted as their positions change.
                ForEach(pages) { page in
                    let active = page.id == item.id
                    content(page.item, active)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .offset(x: page.step * stride + displacement)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : NativeMotion.spring, value: item.id)
            .simultaneousGesture(swipe(stride: stride), including: swipeEnabled ? .all : .subviews)
        }
        .onChange(of: dragging) { if !$0 { settle() } }
    }

    private func swipe(stride: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                let x = value.translation.width
                if horizontal == nil { horizontal = abs(x) > abs(value.translation.height) * 1.25 }
                guard horizontal == true, !reduceMotion else { return }
                let neighbor = x > 0 ? previousItem : nextItem
                if neighbor != nil {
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
        withAnimation(reduceMotion ? nil : NativeMotion.spring) {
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
