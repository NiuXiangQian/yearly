import SwiftUI

private struct RecallPreferences: Decodable {
    var enabled = true
    var hidden_media: [Int] = []
    var hidden_profiles: [Int] = []
    var hidden_days: [String] = []
    var covers: [String: Int] = [:]
}

private struct RecallPage: Decodable {
    let items: [NativeTimelineItem]
    let next_offset: Int?
}

struct NativeFamilyMemories: View {
    @ObservedObject var store: NativeTimelineStore
    @Environment(\.dismiss) private var dismiss
    @State private var yearbook = false
    @State private var year = Calendar(identifier: .gregorian).component(.year, from: .now)
    @State private var options = RecallPreferences()
    @State private var ready = false
    @State private var items: [NativeTimelineItem] = []
    @State private var selected: NativeTimelineItem?
    @State private var diary: NativeTimelineItem?
    @State private var compose: NativeDiaryRequest?
    @State private var replacement: NativeTimelineItem?
    @State private var error = ""
    @State private var loading = false
    @State private var saving = false
    @State private var generation = 0

    private var years: [Int] {
        Set((store.availableYears ?? []) + [year, Calendar(identifier: .gregorian).component(.year, from: .now)]).sorted(by: >)
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("回顾方式", selection: $yearbook) {
                    Text("往年这周").tag(false)
                    Text("家庭年册").tag(true)
                }.pickerStyle(.segmented)
                if yearbook {
                    Picker("年册", selection: $year) {
                        ForEach(years, id: \.self) { value in Text("\(String(value)) 年").tag(value) }
                    }
                }
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red)
                    Button("重新加载") { Task { await load() } }
                }
                if loading { ProgressView() }
                else if !options.enabled && !yearbook {
                    Button("开启往年这周") { change(["kind": "enabled", "value": true]) }.disabled(!ready)
                } else if items.isEmpty && error.isEmpty {
                    Text(yearbook ? "这一年还没有可展示的影像" : "往年这周还没有可展示的影像").foregroundStyle(.secondary)
                }
                ForEach(items) { item in card(item) }
                if ready { preferences }
            }
            .disabled(saving)
            .navigationTitle(yearbook ? "家庭年册" : "往年这周").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if saving { ToolbarItem(placement: .primaryAction) { ProgressView() } }
            }
            .task(id: "\(yearbook)-\(year)") { await load() }
            .refreshable { await load() }
            .sheet(item: $replacement) { item in
                MonthlyChoices(session: store.session, month: String(item.day.prefix(7))) { next in
                    replacement = nil
                    let month = String(item.day.prefix(7))
                    change(["kind": "cover", "month": month, "media_id": next.id,
                            "previous_id": options.covers[month] as Any? ?? NSNull()])
                }
            }
            .sheet(item: $diary) { entry in
                NativeDiaryPreview(session: store.session, initial: entry, profiles: store.profiles, onChanged: reload)
            }
            .sheet(item: $compose) { request in
                NativeDiaryEditor(session: store.session, profiles: store.profiles, request: request, onSaved: reload)
            }
            .fullScreenCover(item: $selected) { item in
                NativeMediaCollection(session: store.session, initial: item, items: items, profiles: store.profiles,
                    onSaved: reload, onDeleted: { _ in reload() })
            }
        }
    }

    private func reload() {
        Task { await load(); await store.reloadLoadedPages() }
    }

    private func card(_ item: NativeTimelineItem) -> some View {
        Section {
            Button { selected = item } label: {
                VStack(alignment: .leading, spacing: 8) {
                    NativeTimelineThumbnail(session: store.session, item: item, file: item.primary)
                        .frame(maxWidth: 500)
                    Text(item.diary_title ?? item.label).font(.headline)
                    if let excerpt = item.diary_excerpt, !excerpt.isEmpty { Text(excerpt).lineLimit(3) }
                    if !item.childAgeCaption.isEmpty { Text(item.childAgeCaption).font(.footnote).foregroundStyle(.secondary) }
                }.padding(.vertical, 4)
            }.buttonStyle(.plain)
            HStack {
                if let id = item.diary_id {
                    Button("看日记") { diary = NativeTimelineItem(id: id, kind: "event", title: item.diary_title) }
                } else if store.session.canEdit {
                    Button("写日记") { compose = NativeDiaryRequest(day: item.day, items: [item]) }
                }
                Spacer()
                if yearbook { Button("换一张") { replacement = item } }
                Menu {
                    Button("不再回顾这张") { setHidden("hidden_media", [item.id], true) }
                    Button("不再回顾这一天") { setHidden("hidden_days", [item.day], true) }
                    ForEach(item.children ?? []) { profile in
                        Button("不再回顾含\(profile.name)的影像") { setHidden("hidden_profiles", [profile.id], true) }
                    }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel("回顾偏好")
            }.buttonStyle(.borderless)
        } header: {
            Text((item.taken_at_local == nil || item.time_unknown == true ? "归档于 " : "") + item.day)
        }
    }

    private var preferences: some View {
        Section {
            Toggle("往年这周", isOn: Binding(get: { options.enabled }, set: { value in change(["kind": "enabled", "value": value]) }))
            if !options.hidden_media.isEmpty || !options.hidden_days.isEmpty || !options.hidden_profiles.isEmpty {
                DisclosureGroup("已隐藏的回忆") {
                    ForEach(options.hidden_profiles, id: \.self) { id in
                        let name = store.profiles.first { $0.id == id }?.name ?? "已隐藏的家人"
                        Button("恢复 " + name) { setHidden("hidden_profiles", [id], false) }
                    }
                    ForEach(options.hidden_days, id: \.self) { day in
                        Button("恢复 " + day) { setHidden("hidden_days", [day], false) }
                    }
                    if !options.hidden_media.isEmpty {
                        Button("恢复已隐藏的 \(options.hidden_media.count) 项影像") { setHidden("hidden_media", options.hidden_media, false) }
                    }
                }
            }
        } footer: { Text("回顾偏好和年册选图仅对自己生效，不影响原始影像或其他家人的时间线。") }
    }

    private func load() async {
        generation += 1
        let ticket = generation
        loading = true; error = ""; items = []; ready = false
        defer { if ticket == generation { loading = false } }
        do {
            let prefs: RecallPreferences = try await store.session.get("/family/preferences", refresh: true)
            let path = "/family/memories?today=" + NativeDay.string(.now) + (yearbook ? "&year=\(year)" : "")
            let page: RecallPage = try await store.session.get(path, refresh: true)
            guard !Task.isCancelled, ticket == generation else { return }
            options = prefs; items = page.items; ready = true
        } catch { if !Task.isCancelled && ticket == generation { self.error = friendly(error) } }
    }

    private func setHidden<T>(_ kind: String, _ values: [T], _ hidden: Bool) {
        change(["kind": kind, "values": values, "hidden": hidden])
    }

    private func change(_ payload: [String: Any]) {
        guard ready, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                options = try await store.session.personal("/family/preferences", method: "PATCH", json: payload)
                await load()
            } catch {
                if (error as? NativeAPIError)?.status == 409 { await load() }
                self.error = friendly(error)
            }
        }
    }
}

private struct MonthlyChoices: View {
    let session: NativeSession
    let month: String
    let choose: (NativeTimelineItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [NativeTimelineItem] = []
    @State private var offset: Int? = 0
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 10) {
                    ForEach(items) { item in
                        Button { choose(item) } label: {
                            NativeTimelineThumbnail(session: session, item: item, file: item.primary)
                        }.accessibilityLabel(item.label + " " + item.day)
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if busy { ProgressView() }
                else if offset != nil { Button("加载更多") { Task { await load() } } }
            }.padding(.horizontal).navigationTitle(month).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
                .task { await load() }
        }
    }

    private func load() async {
        guard let offset, !busy else { return }
        busy = true; error = ""
        defer { busy = false }
        do {
            let path = "/family/memories?today=\(NativeDay.string(.now))&year=\(month.prefix(4))&month=\(month.suffix(2))&offset=\(offset)"
            let page: RecallPage = try await session.get(path, refresh: true)
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            self.offset = page.next_offset
        } catch { self.error = friendly(error) }
    }
}

struct NativeRecallLink: View {
    let store: NativeTimelineStore
    @Binding var showing: Bool
    @State private var first: NativeTimelineItem?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Group {
            if let first {
                Button { showing = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            Text("往年这周").fontWeight(.medium).fixedSize(horizontal: true, vertical: false)
                            Text(first.diary_title ?? first.day)
                                .lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                                .foregroundStyle(NativeTheme.secondaryText)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption)
                    }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else { Color.clear.frame(height: 0) }
        }
        .task(id: showing) {
            guard !showing else { return }
            let path = "/family/memories?today=" + NativeDay.string(.now)
            let page: RecallPage? = try? await store.session.get(path, refresh: true)
            if !Task.isCancelled { first = page?.items.first }
        }
    }
}
