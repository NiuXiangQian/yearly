import SwiftUI
import UIKit

enum NativeMotion {
    static let spring = Animation.interpolatingSpring(stiffness: 300, damping: 27)
    static let duration = 0.4
}

enum NativeAppTab: Int, CaseIterable, Identifiable {
    case album, updates, upload, family, account

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .album: "相册"
        case .updates: "动态"
        case .upload: "上传"
        case .family: "家人"
        case .account: "我的"
        }
    }

    func symbol(active: Bool) -> String {
        switch self {
        case .album: active ? "photo.on.rectangle.fill" : "photo.on.rectangle"
        case .updates: active ? "bell.fill" : "bell"
        case .upload: "plus"
        case .family: active ? "person.2.fill" : "person.2"
        case .account: active ? "person.crop.circle.fill" : "person.crop.circle"
        }
    }
}

struct NativeAlbumNavigation: View {
    @Binding var selection: NativeAppTab
    let readOnly: Bool
    let repeatAlbum: () -> Void
    @ObservedObject private var alerts = FamilyAlerts.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NativeAppTab.allCases.filter { !readOnly || $0 != .upload }) { tab in
                let active = selection == tab
                Button {
                    if active && tab == .album { repeatAlbum() }
                    else if active && tab == .updates { alerts.showNewest() }
                    else { selection = tab }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol(active: active))
                            .font(.system(size: tab == .upload ? 19 : 21, weight: tab == .upload ? .bold : .medium))
                            .frame(width: 38, height: 27)
                            .foregroundStyle(tab == .upload ? NativeTheme.onAccent : active ? NativeTheme.accent : NativeTheme.secondaryText)
                            .background {
                                if tab == .upload { RoundedRectangle(cornerRadius: 10).fill(NativeTheme.accent) }
                            }
                            .overlay(alignment: .topTrailing) {
                                if tab == .updates && alerts.unread > 0 {
                                    Text(alerts.unread > 99 ? "99+" : String(alerts.unread))
                                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                        .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18)
                                        .background(NativeTheme.unreadBadge, in: Capsule())
                                        .offset(x: 5, y: -4)
                                }
                            }
                        Text(tab.title).font(.caption2.weight(active ? .semibold : .medium))
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .foregroundStyle(active ? NativeTheme.accent : NativeTheme.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: size.isAccessibilitySize ? 64 : 56)
                    .contentShape(Rectangle())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: active)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityValue(tab == .updates ? "\(alerts.unread) 项未读" : "")
                .accessibilityHint(active && tab == .album ? "再点一次返回相册或回到顶部" : active && tab == .updates ? "再点一次查看最新上传" : "")
                .accessibilityIdentifier("app-tab-\(tab.rawValue)")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8).padding(.top, 4)
        .background(NativeTheme.background.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider() }
    }
}

struct NativePageHeading<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            if !size.isAccessibilitySize { Spacer(minLength: 8) }
            HStack(spacing: 8) { actions() }
                .font(.system(size: 21, weight: .medium))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.leading, 19).padding(.trailing, 10).padding(.top, 5)
        .background(NativeTheme.background)
    }
}

struct NativeSegmentPages: View {
    let titles: [String]
    let pages: [AnyView]
    @State private var selected = 0
    @State private var position: CGFloat = 0
    @State private var dragging = false
    @State private var dragOrigin: CGFloat = 0
    @State private var settling: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let current = position
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(titles.indices, id: \.self) { index in
                        let emphasis = max(0, 1 - abs(current - CGFloat(index)))
                        Button {
                            settle(on: index)
                        } label: {
                            Text(titles[index]).font(Font(UIFont.systemFont(ofSize: 14, weight: UIFont.Weight(rawValue: UIFont.Weight.regular.rawValue + emphasis * (UIFont.Weight.semibold.rawValue - UIFont.Weight.regular.rawValue)))))
                                .foregroundStyle(NativeTheme.accent.opacity(0.5 + emphasis * 0.5))
                                .frame(maxWidth: .infinity).frame(minHeight: 48)
                        }.buttonStyle(.plain).accessibilityAddTraits(selected == index ? .isSelected : [])
                    }
                }.overlay(alignment: .bottomLeading) {
                    NativeWormUnderline(position: current, count: pages.count).fill(NativeTheme.accent).frame(height: 3)
                }
                HStack(spacing: 0) {
                    ForEach(pages.indices, id: \.self) { index in
                        pages[index].frame(width: width).accessibilityHidden(selected != index)
                            .allowsHitTesting(selected == index)
                    }
                }.frame(width: width, alignment: .leading).offset(x: -current * width)
                    .simultaneousGesture(DragGesture(minimumDistance: 15)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            if !dragging { settling?.cancel(); dragOrigin = position; dragging = true }
                            position = min(CGFloat(pages.count - 1), max(0, dragOrigin - value.translation.width / max(1, width)))
                        }.onEnded { _ in
                            guard dragging else { return }
                            dragging = false
                            settle(on: min(pages.count - 1, max(0, Int(position.rounded()))))
                        })
            }.clipped()
        }.onDisappear { settling?.cancel() }
    }

    private func settle(on index: Int) {
        settling?.cancel()
        selected = index
        guard !reduceMotion else { position = CGFloat(index); return }
        let origin = position, target = CGFloat(index)
        settling = Task { @MainActor in
            let started = Date.timeIntervalSinceReferenceDate
            while !Task.isCancelled {
                let elapsed = min(1, (Date.timeIntervalSinceReferenceDate - started) / NativeMotion.duration)
                position = elapsed == 1 ? target : origin + (target - origin) * (1 - exp(-7 * elapsed) * cos(10 * elapsed))
                if elapsed == 1 { return }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }
}

private struct NativeWormUnderline: Shape {
    var position: CGFloat
    let count: Int
    var animatableData: CGFloat { get { position } set { position = newValue } }
    func path(in rect: CGRect) -> Path {
        let base = floor(position), fraction = position - base, width = rect.width / CGFloat(count)
        let left = (base + fraction * fraction) * width
        let right = (base + 2 - pow(1 - fraction, 2)) * width
        return Path(roundedRect: CGRect(x: left + 10, y: 0, width: max(0, right - left - 20), height: 3), cornerRadius: 2)
    }
}

struct NativeAlbumShortcutStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
