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

struct NativeProfileSuggestion: Identifiable {
    let id: Int
    let name: String
    let similarity: Double
    let thumbnail: String
}

struct NativeInlineProfilePicker: View {
    struct Shortcut: Identifiable {
        let title: String
        let selected: Bool
        let action: () -> Void
        var id: String { title }
    }

    let title: String
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Set<Int>
    var singleSelection = false
    var quickLimit: Int? = nil
    var currentProfileID: Int? = nil
    var suggestions: [NativeProfileSuggestion] = []
    var shortcuts: [Shortcut] = []
    var loading = false
    var error = ""
    var retry: (() -> Void)? = nil
    @State private var expanded = false
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    private var historyKey: NativeInputHistory.Key { .account(.profileSearch, scope: session.cacheScope) }

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggestedIDs = Set(suggestions.map(\.id))
        let regular = profiles.filter { !suggestedIDs.contains($0.id) }
        let limit = quickLimit.map { max(0, $0 - suggestions.count) } ?? regular.count
        let defaultIDs = Set(regular.prefix(limit).map(\.id)).union(suggestedIDs)
        let quickIDs = defaultIDs.union(selection)
        let canExpand = profiles.contains { !defaultIDs.contains($0.id) }
        let showAll = expanded || !canExpand
        let visible = profiles.filter { profile in
            (showAll || quickIDs.contains(profile.id)) && (query.isEmpty ||
                [profile.displayName, profile.name, profile.portraitSubtitle].contains { $0.localizedStandardContains(query) })
        }
        let visibleSuggestions = query.isEmpty ? suggestions : suggestions.filter { $0.name.localizedStandardContains(query) }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if !singleSelection && !selection.isEmpty {
                    Spacer(minLength: 0)
                    Text("已选 \(selection.count) 个").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                }
            }
            if loading && profiles.isEmpty {
                ProgressView("正在读取档案…")
            }
            if !error.isEmpty {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(NativeTheme.inputError)
                if let retry {
                    Button("重新读取档案", action: retry).buttonStyle(NativeActionStyle(kind: .quiet, compact: true))
                }
            }
            if showAll && profiles.count > 8 {
                NativeFormField(title: "搜索档案") {
                    TextField("", text: $search, prompt: NativeTheme.inputPrompt("姓名、昵称或关系"))
                        .submitLabel(.search)
                        .focused($searchFocused)
                        .onSubmit {
                            NativeInputHistory.shared.record(query, for: historyKey)
                            searchFocused = false
                        }
                }
                if searchFocused && query.isEmpty {
                    NativeRecentSearches(key: historyKey) { value in
                        search = value
                        NativeInputHistory.shared.record(value, for: historyKey)
                        searchFocused = false
                    }
                }
            }
            if !visible.isEmpty || !visibleSuggestions.isEmpty {
                NativeProfileGrid(session: session, profiles: visible, selection: selection,
                    suggestions: visibleSuggestions, currentProfileID: currentProfileID) { id in
                    NativeInputHistory.shared.record(query, for: historyKey)
                    if singleSelection { selection = [id] }
                    else if selection.contains(id) { selection.remove(id) }
                    else { selection.insert(id) }
                }
                .disabled(loading || !error.isEmpty)
            } else if !loading && error.isEmpty {
                Text(query.isEmpty ? "暂无可选档案" : "没有匹配的档案")
                    .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
            }
            if !shortcuts.isEmpty || canExpand {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions(canExpand: canExpand) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 0) { actions(canExpand: canExpand) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func actions(canExpand: Bool) -> some View {
        ForEach(shortcuts) { shortcut in
            Button(action: shortcut.action) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .opacity(shortcut.selected ? 1 : 0)
                        .accessibilityHidden(true)
                    Text(shortcut.title)
                }
            }
            .buttonStyle(NativeActionStyle(kind: shortcut.selected ? .secondary : .quiet, compact: true, accent: profileSelectionColor))
            .accessibilityAddTraits(shortcut.selected ? .isSelected : [])
        }
        if canExpand {
            Button(expanded ? "收起档案" : "展开全部档案") {
                expanded.toggle()
                if !expanded { search = "" }
            }
            .buttonStyle(NativeActionStyle(kind: .quiet, compact: true, accent: profileSelectionColor))
        }
    }
}

private struct NativeProfileGrid: View {
    let session: NativeSession
    let profiles: [UploadProfile]
    let selection: Set<Int>
    var suggestions: [NativeProfileSuggestion] = []
    var currentProfileID: Int? = nil
    let select: (Int) -> Void
    @ScaledMetric(relativeTo: .caption) private var tileWidth: CGFloat = 68

    var body: some View {
        let names = Dictionary(grouping: profiles, by: \.displayName)
        let suggestedIDs = Set(suggestions.map(\.id))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth, maximum: max(100, tileWidth)), spacing: 8)],
                  alignment: .leading, spacing: 8) {
            ForEach(suggestions) { suggestion in
                suggestionButton(suggestion)
            }
            ForEach(profiles.filter { !suggestedIDs.contains($0.id) }) { profile in
                profileButton(profile, showsDetail: !suggestions.isEmpty || (names[profile.displayName]?.count ?? 0) > 1)
            }
        }
    }

    private func profileButton(_ profile: UploadProfile, showsDetail: Bool) -> some View {
        let detail = profile.status == "archived" ? "\(profile.portraitSubtitle) · 已归档" : profile.portraitSubtitle
        let subtitle = profile.name == profile.displayName ? detail : profile.name
        return tile(id: profile.id, name: profile.displayName, subtitle: showsDetail ? subtitle : nil,
                    accessibilityDetail: detail, isCurrentProfile: profile.id == currentProfileID) {
            NativeFamilyAvatar(session: session, mediaID: profile.avatar_media_id, name: profile.displayName,
                               pet: profile.isPet, color: profile.portraitColor, size: 36)
        }
    }

    private func suggestionButton(_ suggestion: NativeProfileSuggestion) -> some View {
        let similarity = suggestion.similarity.formatted(.number.precision(.fractionLength(2)))
        return tile(id: suggestion.id, name: suggestion.name, subtitle: "可能是 · \(similarity)",
                    accessibilityDetail: "推荐档案，相似度 \(similarity)，供人工判断") {
            if let raw = suggestion.thumbnail.split(separator: ",").last,
               let data = Data(base64Encoded: String(raw)), let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 36, height: 36).clipShape(Circle())
            } else {
                let profile = profiles.first { $0.id == suggestion.id }
                NativeFamilyAvatar(session: session, mediaID: profile?.avatar_media_id, name: suggestion.name,
                                   pet: profile?.isPet ?? false, color: profile?.portraitColor ?? ProfileColor.color(nil), size: 36)
            }
        }
    }

    private func tile<Portrait: View>(id: Int, name: String, subtitle: String?, accessibilityDetail: String,
                                      isCurrentProfile: Bool = false,
                                      @ViewBuilder portrait: () -> Portrait) -> some View {
        let selected = selection.contains(id)
        let shape = RoundedRectangle(cornerRadius: 12)
        return Button { select(id) } label: {
            VStack(spacing: 6) {
                portrait()
                    .accessibilityHidden(true)
                    .overlay(alignment: .topLeading) {
                        if isCurrentProfile {
                            Text("我")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(NativeTheme.accent)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(NativeTheme.surface, in: Capsule())
                                .offset(x: -4, y: -2)
                                .accessibilityHidden(true)
                        }
                    }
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
                Text(name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                if let subtitle {
                    Text(subtitle)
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
        .accessibilityLabel(isCurrentProfile ? Text("\(name)，我") : Text(name))
        .accessibilityValue(accessibilityDetail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct NativeSingleProfilePickerField: View {
    let title: String
    let session: NativeSession
    let profiles: [UploadProfile]
    @Binding var selection: Int
    var emptyLabel = "未选择"
    var ignoredLabel: String? = nil
    var suggestions: [NativeProfileSuggestion] = []
    var quickLimit: Int? = 4
    var loading = false
    var error = ""
    var retry: (() -> Void)? = nil

    private var shortcuts: [NativeInlineProfilePicker.Shortcut] {
        var result = [NativeInlineProfilePicker.Shortcut(title: emptyLabel, selected: selection == 0, action: { selection = 0 })]
        if let ignoredLabel {
            result.append(.init(title: ignoredLabel, selected: selection == -1, action: { selection = -1 }))
        }
        return result
    }

    var body: some View {
        NativeInlineProfilePicker(title: title, session: session, profiles: profiles,
            selection: Binding(get: { selection > 0 ? [selection] : [] }, set: { selection = $0.first ?? 0 }),
            singleSelection: true, quickLimit: quickLimit, suggestions: suggestions, shortcuts: shortcuts,
            loading: loading, error: error, retry: retry)
    }
}
