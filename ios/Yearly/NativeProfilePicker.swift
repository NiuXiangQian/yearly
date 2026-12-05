import SwiftUI

enum ProfileColor {
    static let fallback = "#bf775d"

    static func color(_ hex: String?) -> Color {
        let text = hex ?? fallback
        let rgb = text.hasPrefix("#") && text.count == 7 ? UInt32(text.dropFirst(), radix: 16) ?? 0xbf775d : 0xbf775d
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    static func hex(_ color: Color) -> String? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        let rgb = [red, green, blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", rgb[0], rgb[1], rgb[2])
    }
}

extension UploadProfile {
    var displayName: String { nickname.isEmpty ? name : nickname }
    var isPet: Bool { profile_type == "pet" }
    var portraitColor: Color { ProfileColor.color(theme_color) }
    var kindLabel: String { isPet ? "宠物" : profile_type == "child" ? "孩子" : "人物" }

    var portraitSubtitle: String {
        let details = isPet ? [species, breed].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            : relationship ?? ""
        return details.isEmpty || details == displayName ? kindLabel : details
    }
}

private let profileSelectionColor = Color(UIColor {
    $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.68, green: 0.82, blue: 0.74, alpha: 1)
        : UIColor(red: 0.18, green: 0.36, blue: 0.28, alpha: 1)
})

private let onProfileSelectionColor = Color(UIColor {
    $0.userInterfaceStyle == .dark ? UIColor(red: 0.09, green: 0.18, blue: 0.13, alpha: 1) : .white
})

struct NativeProfileChoiceRow<Portrait: View>: View {
    let title: String
    let detail: String?
    let selected: Bool
    @ViewBuilder var portrait: () -> Portrait

    var body: some View {
        HStack(spacing: 12) {
            portrait().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.medium))
                .foregroundStyle(selected ? profileSelectionColor : NativeTheme.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 7)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NativeProfilePicker: View {
    struct Shortcut: Identifiable {
        let title: String
        let symbol: String
        let selected: () -> Bool
        let action: () -> Void
        var id: String { title }
    }

    let title: String
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Set<Int>
    var shortcuts: [Shortcut] = []
    var singleSelection = false
    var showsDone = true
    var hint: String? = nil
    var loading = false
    var error = ""
    var retry: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .subheadline) private var chipHeight: CGFloat = 44
    @State private var search = ""
    private var historyKey: NativeInputHistory.Key { .account(.profileSearch, scope: session.cacheScope) }

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = profiles.filter { profile in
            query.isEmpty || [profile.label, profile.name, profile.portraitSubtitle].contains {
                $0.localizedStandardContains(query)
            }
        }
        VStack(spacing: 0) {
            if !singleSelection { selectedProfiles }
            if let hint, query.isEmpty {
                Text(hint)
                    .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if loading && profiles.isEmpty {
                        ProgressView("正在读取档案…")
                    } else if !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(NativeTheme.inputError)
                        if let retry { Button("重新读取档案", action: retry) }
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? "暂无可选档案" : "没有匹配的档案").foregroundStyle(NativeTheme.secondaryText)
                        if !query.isEmpty { Button("清除搜索") { search = "" } }
                    } else {
                        profileSection("家人", profiles: matches.filter { !$0.isPet })
                        profileSection("宠物", profiles: matches.filter(\.isPet))
                    }
                    if query.isEmpty && !shortcuts.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { shortcutButtons }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 0) { shortcutButtons }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索姓名、昵称或关系")
        .searchSuggestions {
            if query.isEmpty {
                NativeRecentSearches(key: historyKey) { value in
                    search = value
                    NativeInputHistory.shared.record(value, for: historyKey)
                }
            }
        }
        .onSubmit(of: .search) { NativeInputHistory.shared.record(query, for: historyKey) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsDone {
                Button { dismiss() } label: { Text("完成").frame(maxWidth: .infinity) }
                    .buttonStyle(NativeActionStyle(kind: .primary, accent: profileSelectionColor, onAccent: onProfileSelectionColor))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.bar)
            }
        }
    }

    private var shortcutButtons: some View {
        ForEach(shortcuts) { shortcut in
            let selected = shortcut.selected()
            Button {
                shortcut.action()
                if singleSelection { dismiss() }
            } label: {
                Label(shortcut.title, systemImage: selected ? "checkmark" : shortcut.symbol)
            }
            .buttonStyle(NativeActionStyle(kind: selected ? .secondary : .quiet, compact: true, accent: profileSelectionColor))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var selectedProfiles: some View {
        let minimumChipHeight = max(44, chipHeight)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("已选 \(selection.count) 个档案").font(.subheadline.weight(.semibold)).monospacedDigit()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !selection.isEmpty {
                    Button("清除已选") { selection = [] }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(profileSelectionColor)
                        .frame(minHeight: 44)
                }
            }
            .frame(minHeight: 40)
            .padding(.horizontal, 16)
            let selected = profiles.filter { selection.contains($0.id) }
            if !selected.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(selected) { profile in
                            Button {
                                selection.remove(profile.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(profile.displayName).lineLimit(1)
                                    Image(systemName: "xmark").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(profileSelectionColor.opacity(0.12), in: Capsule())
                                .frame(minHeight: minimumChipHeight)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).foregroundStyle(profileSelectionColor)
                            .accessibilityLabel("移除\(profile.displayName)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: minimumChipHeight)
            }
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private func profileSection(_ title: String, profiles: [UploadProfile]) -> some View {
        if !profiles.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(NativeTheme.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                NativeProfileGrid(session: session, profiles: profiles, selection: selection) { profile in
                    NativeInputHistory.shared.record(search, for: historyKey)
                    if singleSelection {
                        selection = [profile.id]
                        dismiss()
                    } else if selection.contains(profile.id) {
                        selection.remove(profile.id)
                    } else {
                        selection.insert(profile.id)
                    }
                }
            }
        }
    }
}

struct NativeProfilePickerLink: View {
    let title: String
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Set<Int>
    var emptyLabel = "未关联"
    var emptySymbol: String? = nil

    private var summary: String {
        let names = profiles.filter { selection.contains($0.id) }.map(\.displayName)
        return names.isEmpty ? (selection.isEmpty ? emptyLabel : "已选 \(selection.count) 个档案") : names.joined(separator: "、")
    }

    var body: some View {
        NavigationLink {
            NativeProfilePicker(title: title, session: session, profiles: profiles, selection: $selection,
                shortcuts: emptySymbol.map { symbol in
                    [NativeProfilePicker.Shortcut(title: emptyLabel, symbol: symbol, selected: { selection.isEmpty }, action: { selection = [] })]
                } ?? [])
        } label: {
            NativeSettingsLabel(title: title, symbol: "person.2", detail: summary)
                .lineLimit(2)
        }
    }
}

struct NativeInlineProfilePicker: View {
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Set<Int>
    var showsAllProfiles = false
    @State private var shownSelection: Set<Int> = []

    var body: some View {
        let quickLimit = 8
        let quickIDs = Set(profiles.prefix(quickLimit).map(\.id)).union(shownSelection).union(selection)
        let visibleProfiles = showsAllProfiles ? profiles : profiles.filter { quickIDs.contains($0.id) }
        Section {
            if visibleProfiles.isEmpty {
                Text("暂无可选档案").foregroundStyle(NativeTheme.secondaryText)
            } else {
                NativeProfileGrid(session: session, profiles: visibleProfiles, selection: selection) { profile in
                    if selection.contains(profile.id) { selection.remove(profile.id) }
                    else { selection.insert(profile.id) }
                }
                .padding(.vertical, 4)
                if !showsAllProfiles && profiles.count > quickLimit {
                    NavigationLink {
                        NativeProfilePicker(title: "人物与宠物", session: session, profiles: profiles, selection: $selection)
                    } label: {
                        Label("查看全部档案", systemImage: "magnifyingglass")
                    }
                }
            }
        } header: {
            HStack {
                Text("人物与宠物")
                Spacer(minLength: 8)
                if !selection.isEmpty {
                    Text("已选 \(selection.count) 个").monospacedDigit()
                }
            }
        }
        // Keep an extra profile visible after it is deselected, so the grid stays in place.
        .onAppear { shownSelection.formUnion(selection) }
        .onChange(of: selection) { shownSelection.formUnion($0) }
    }
}

private struct NativeProfileGrid: View {
    let session: NativeSession
    let profiles: [UploadProfile]
    let selection: Set<Int>
    let select: (UploadProfile) -> Void
    @ScaledMetric(relativeTo: .caption) private var tileWidth: CGFloat = 68

    var body: some View {
        let names = Dictionary(grouping: profiles, by: \.displayName)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth, maximum: max(100, tileWidth)), spacing: 8)],
                  alignment: .leading, spacing: 8) {
            ForEach(profiles) { profile in
                profileButton(profile, showsDetail: (names[profile.displayName]?.count ?? 0) > 1)
            }
        }
    }

    private func profileButton(_ profile: UploadProfile, showsDetail: Bool) -> some View {
        let selected = selection.contains(profile.id)
        let shape = RoundedRectangle(cornerRadius: 12)
        let detail = profile.status == "archived" ? "\(profile.portraitSubtitle) · 已归档" : profile.portraitSubtitle
        return Button { select(profile) } label: {
            VStack(spacing: 6) {
                NativeFamilyAvatar(session: session, mediaID: profile.avatar_media_id, name: profile.displayName,
                                   pet: profile.isPet, color: profile.portraitColor, size: 36)
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(onProfileSelectionColor)
                                .frame(width: 18, height: 18)
                                .background(profileSelectionColor, in: Circle())
                                .offset(x: 4)
                                .accessibilityHidden(true)
                        }
                    }
                Text(profile.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                if showsDetail {
                    Text(profile.name == profile.displayName ? detail : profile.name)
                        .font(.caption2).foregroundStyle(NativeTheme.secondaryText)
                        .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? profileSelectionColor.opacity(0.12) : Color.primary.opacity(0.05), in: shape)
            .overlay {
                if selected { shape.strokeBorder(profileSelectionColor.opacity(0.65)).allowsHitTesting(false) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.displayName)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NativeSingleProfilePickerField: View {
    let title: String
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Int
    var emptyLabel = "请选择"
    var ignoredLabel: String? = nil
    @State private var choosing = false

    private var shortcuts: [NativeProfilePicker.Shortcut] {
        var options = [NativeProfilePicker.Shortcut(title: emptyLabel, symbol: "person.crop.circle.badge.questionmark",
            selected: { selection == 0 }, action: { selection = 0 })]
        if let ignoredLabel {
            options.append(.init(title: ignoredLabel, symbol: "eye.slash", selected: { selection == -1 }, action: { selection = -1 }))
        }
        return options
    }

    var body: some View {
        let summary = profiles.first { $0.id == selection }?.displayName ?? (selection == -1 ? ignoredLabel : nil) ?? emptyLabel
        Button { choosing = true } label: {
            HStack(spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(summary).font(.subheadline).foregroundStyle(NativeTheme.secondaryText).lineLimit(2)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(NativeTheme.secondaryText).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $choosing) {
            NavigationStack {
                NativeProfilePicker(title: title, session: session, profiles: profiles,
                    selection: Binding(get: { [selection] }, set: { selection = $0.first ?? 0 }),
                    shortcuts: shortcuts, singleSelection: true, showsDone: false)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { choosing = false } }
                    }
            }
        }
    }
}
