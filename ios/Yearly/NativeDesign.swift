import SwiftUI

enum NativeAppearance: String, CaseIterable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct NativeAppearanceOverride: UIViewRepresentable {
    let appearance: NativeAppearance

    func makeUIView(context: Context) -> WindowView {
        let view = WindowView()
        view.isUserInteractionEnabled = false
        view.style = appearance.interfaceStyle
        return view
    }

    func updateUIView(_ view: WindowView, context: Context) {
        view.style = appearance.interfaceStyle
    }

    final class WindowView: UIView {
        var style: UIUserInterfaceStyle = .unspecified {
            didSet { applyStyle() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }

        private func applyStyle() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}

struct UploadPermissionControls: View {
    @Binding var permissions: UploadPermissions

    var body: some View {
        Toggle("允许通过外链分享", isOn: $permissions.linkSharingAllowed)
            .accessibilityIdentifier("upload-allow-sharing")
        Toggle("仅管理员可见", isOn: $permissions.adminsOnly)
            .accessibilityIdentifier("upload-admins-only")
    }

    static let explanation = "关闭分享后，家庭成员仍可按原权限查看。仅管理员可见的影像不会出现在分享链接里。"
}

enum NativeTheme {
    static let unreadBadge = Color(red: 0.73, green: 0.13, blue: 0.18)
    static let accent = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.65, green: 0.80, blue: 0.94, alpha: 1)
        : UIColor(red: 0.18, green: 0.34, blue: 0.49, alpha: 1) })
    static let onAccent = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.08, green: 0.15, blue: 0.23, alpha: 1) : .white })
    static let background = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.08, green: 0.12, blue: 0.17, alpha: 1)
        : UIColor(red: 0.95, green: 0.96, blue: 0.97, alpha: 1) })
    static let surface = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.12, green: 0.18, blue: 0.25, alpha: 1) : .white })
    static let secondaryText = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.71, green: 0.77, blue: 0.84, alpha: 1)
        : UIColor(red: 0.32, green: 0.39, blue: 0.47, alpha: 1) })
    static let inputSecondaryText = Color.primary.opacity(0.64)
    static let inputError = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.62, blue: 0.60, alpha: 1)
        : UIColor(red: 0.67, green: 0.17, blue: 0.20, alpha: 1) })
    static let display = Font.system(.largeTitle, design: .serif).weight(.semibold)
    static let line = Color(UIColor.separator).opacity(0.35)
    static let timelineBadgeBackground = Color.white.opacity(0.88)

    static func inputPrompt(_ label: String) -> Text {
        Text(label).foregroundColor(inputSecondaryText)
    }
}

struct NativeFormField<Input: View, Accessory: View>: View {
    let title: String
    let hint: String?
    let error: String?
    let accessory: Accessory
    @ViewBuilder var input: () -> Input
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    init(title: String, hint: String? = nil, error: String? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder input: @escaping () -> Input) {
        self.title = title
        self.hint = hint
        self.error = error
        self.accessory = accessory()
        self.input = input
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(enabled ? .primary : .secondary)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                input()
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(enabled ? .primary : .secondary)
                    .tint(NativeTheme.accent)
                    .accessibilityLabel(title)
                    .focused($focused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48)
                    .background {
                        Rectangle().fill(.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { if enabled { focused = true } }
                            .accessibilityHidden(true)
                    }
                accessory
            }
            .nativeInputSurface(focused: focused, invalid: error != nil)
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(NativeTheme.inputError)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(NativeTheme.inputSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

extension NativeFormField where Accessory == EmptyView {
    init(title: String, hint: String? = nil, error: String? = nil, @ViewBuilder input: @escaping () -> Input) {
        self.init(title: title, hint: hint, error: error, accessory: { EmptyView() }, input: input)
    }
}

struct NativeHistoryMenu: View {
    let key: NativeInputHistory.Key
    let label: String
    @Binding var text: String
    @ObservedObject private var history = NativeInputHistory.shared

    var body: some View {
        let entries = history.entries(for: key)
        if !entries.isEmpty {
            Menu {
                ForEach(entries, id: \.self) { value in
                    Button(value) { text = value }
                }
                Divider()
                Button("清空历史", role: .destructive) { history.clear(key) }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(label)
        }
    }
}

struct NativeRecentSearches: View {
    let key: NativeInputHistory.Key
    var matching = ""
    let select: (String) -> Void
    @ObservedObject private var history = NativeInputHistory.shared

    var body: some View {
        let term = matching.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = history.entries(for: key).filter {
            term.isEmpty || ($0 != term && $0.localizedStandardContains(term))
        }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text("最近搜索").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button("清空") { history.clear(key) }
                        .font(.subheadline)
                        .foregroundStyle(NativeTheme.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("清空搜索历史")
                }
                ForEach(entries, id: \.self) { value in
                    Divider()
                    Button { select(value) } label: {
                        Label {
                            Text(value).lineLimit(2)
                        } icon: {
                            Image(systemName: "clock").foregroundStyle(NativeTheme.secondaryText).accessibilityHidden(true)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

private struct NativeInputSurface: ViewModifier {
    var focused: Bool
    var invalid: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    private var border: Color {
        if invalid { return NativeTheme.inputError }
        if focused && enabled { return NativeTheme.accent.opacity(contrast == .increased ? 1 : 0.8) }
        if !enabled { return Color.primary.opacity(0.08) }
        return Color.primary.opacity(contrast == .increased ? 0.55 : 0.14)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content
            .background(Color.primary.opacity(enabled ? 0.05 : 0.025), in: shape)
            .overlay {
                shape.strokeBorder(border, lineWidth: focused && enabled ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func nativeInputSurface(focused: Bool, invalid: Bool = false) -> some View {
        modifier(NativeInputSurface(focused: focused, invalid: invalid))
    }
}

struct NativeActionStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet, destructive }
    var kind: Kind = .secondary
    var compact = false
    var accent = NativeTheme.accent
    var onAccent = NativeTheme.onAccent
    @Environment(\.isEnabled) private var enabled

    private var foreground: Color {
        switch kind {
        case .primary: onAccent
        case .destructive: .red
        case .secondary, .quiet: accent
        }
    }
    private var background: Color {
        switch kind {
        case .primary: accent
        case .secondary: accent.opacity(0.09)
        case .destructive: .red.opacity(0.08)
        case .quiet: .clear
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font((compact ? Font.subheadline : .body).weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(configuration.role == .destructive ? Color.red : foreground)
            .padding(.horizontal, compact ? 12 : 18)
            .padding(.vertical, 6)
            .frame(minHeight: compact ? 44 : 48)
            .background(configuration.role == .destructive ? Color.red.opacity(0.08) : background, in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(accent.opacity(0.13), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
    }
}

struct NativeSettingsLabel: View {
    let title: String
    let symbol: String
    var detail: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(NativeTheme.accent).frame(width: 38, height: 38)
                .background(NativeTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 5)
    }
}

struct NativeFilterOption: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 12)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(selected ? NativeTheme.accent : Color.secondary.opacity(0.4))
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.borderless).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
