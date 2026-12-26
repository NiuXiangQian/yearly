import SwiftUI

struct NativeFamilyAge: View {
    @ObservedObject var store: NativeTimelineStore
    @NativeDismiss private var dismiss
    @State private var primary: Int?
    @State private var secondary: Int?
    @State private var months = false
    @State private var age = 2
    @State private var loading = true

    init(store: NativeTimelineStore, primaryID: Int? = nil) {
        self.store = store
        _primary = State(initialValue: primaryID)
    }

    private var children: [UploadProfile] {
        store.profiles.filter { $0.isChild && $0.birthday != nil && $0.growth_enabled == true && $0.status == "active" }
    }
    private var first: Int? { primary ?? children.first?.id }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if children.isEmpty {
                        if loading { ProgressView() }
                        else { Text("请先在家人档案填写孩子的生日，开启成长记录后就可以按年龄看照片了。") }
                    } else {
                        Picker("年龄单位", selection: $months) {
                            Text("按周岁").tag(false)
                            Text("按月龄").tag(true)
                        }.pickerStyle(.segmented)
                        Stepper(value: $age, in: 0...(months ? 240 : 120)) {
                            Text(months ? "\(age) 个月" : "\(age) 岁").font(.title2.bold()).monospacedDigit()
                        }
                        HStack {
                            Picker("孩子", selection: Binding(get: { first }, set: { primary = $0; if $0 == secondary { secondary = nil } })) {
                                ForEach(children) { child in Text(child.name).tag(Optional(child.id)) }
                            }
                            Spacer()
                            Picker("同龄对比", selection: $secondary) {
                                Text("添加对比").tag(Int?.none)
                                ForEach(children.filter { $0.id != first }) { child in Text(child.name).tag(Optional(child.id)) }
                            }.disabled(children.count < 2)
                        }.pickerStyle(.menu)
                        Text("按各自生日和实际拍摄日期计算。拍摄时间未知的影像不参与对比。").font(.footnote).foregroundStyle(.secondary)
                        HStack(alignment: .top, spacing: 10) {
                            ForEach([first, secondary].compactMap { $0 }, id: \.self) { id in
                                NativeAgeColumn(store: store, child: id, age: age, monthly: months, close: { dismiss() })
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }.padding()
            }
            .navigationTitle("按年龄看").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onChange(of: months) { age = $0 ? min(240, age * 12) : age / 12 }
            .task { await store.loadProfiles(); loading = false }
        }
    }
}

private struct NativeAgeColumn: View {
    let store: NativeTimelineStore
    let child, age: Int
    let monthly: Bool
    let close: () -> Void
    @State private var items: [NativeTimelineItem] = []
    @State private var selected: NativeTimelineItem?
    @State private var cursor: String?
    @State private var error = ""
    @State private var loading = false
    @State private var total = 0
    @State private var ticket = 0
    private var query: String {
        "/timeline?date_basis=capture&order=asc&child_id=\(child)&age_months=\(age * (monthly ? 1 : 12))&age_span=\(monthly ? "month" : "year")"
    }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if !loading || !items.isEmpty {
                Text(total == 0 ? "这个年龄暂无影像" : "\(total) 项").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Button { selected = item } label: {
                    VStack(alignment: .leading) {
                        NativeTimelineThumbnail(session: store.session, item: item, file: item.primary)
                        Text(String(item.previewDateTime.prefix(10))).font(.caption)
                        if let caption = item.children?.first(where: { $0.id == child })?.age {
                            Text(caption).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(.plain)
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.red)
                Button("重试") { Task { await load(more: cursor != nil) } }
            } else if loading { ProgressView() }
            else if cursor != nil { Button("加载更多") { Task { await load(more: true) } } }
        }
        .task(id: query) { await load() }
        .nativeSheet(item: $selected) { item in
            NativeMediaCollection(session: store.session, initial: item, items: items, profiles: store.profiles,
                onSaved: { Task { await load() } }, onDeleted: { _ in Task { await load() } },
                onLocate: { current in selected = nil; close(); store.locate(current) })
        }
    }

    private func load(more: Bool = false) async {
        ticket += 1
        let current = ticket
        error = ""; loading = true
        if !more { items = []; cursor = nil; total = 0 }
        defer { if current == ticket { loading = false } }
        do {
            let path = query + (cursor.map { "&cursor=" + $0 } ?? "")
            let page: NativeTimelinePage = try await store.session.get(path, refresh: true)
            guard current == ticket, !Task.isCancelled else { return }
            items += page.items
            cursor = page.next_cursor
            total = page.total
        } catch { if current == ticket && !Task.isCancelled { self.error = friendly(error) } }
    }
}
