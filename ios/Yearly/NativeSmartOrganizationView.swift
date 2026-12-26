import SwiftUI

private struct ReviewRun: Identifiable {
    let subjects: [MemoryReviewSubject]
    let start: String
    var preferred: Int? = nil
    var continuous = true
    var id: String { start }
}

struct NativeOrganizationHomeView: View {
    private enum Destination: String, Hashable { case manual, duplicates, people, automatic, settings, stories }
    @StateObject private var store: NativeMemoryReviewStore
    @StateObject private var highlights: NativeHighlightStore
    @State private var records = false
    @State private var entry: NativeTimelineItem?
    @State private var skipped = Set<String>()
    @State private var excluded = Set<String>()
    @State private var overrides: [String: Int] = [:]
    @State private var run: ReviewRun?
    @State private var route: Destination?
    @State private var refreshed = false
    @State private var stale = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    let onUpdated: () -> Void

    init(session: NativeSession, onUpdated: @escaping () -> Void = {}) {
        _store = StateObject(wrappedValue: NativeMemoryReviewStore(session: session))
        _highlights = StateObject(wrappedValue: NativeHighlightStore(session: session))
        self.onUpdated = onUpdated
    }

    private var count: Int { store.pendingFaceCount + (store.pets?.pending_pets ?? 0) }
    private var deferred: [MemoryReviewSubject] { store.subjects.filter { skipped.contains($0.id) } }

    var body: some View {
        Group {
            if store.session.isAdmin {
                VStack(spacing: 0) {
                    HStack(spacing: 20) {
                        tab(false, label: count == 0 ? "待确认" : "待确认 \(count)")
                        tab(true, label: "整理记录")
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 18).overlay(alignment: .bottom) { Divider() }
                    if records { history } else { pending }
                }
                .background(NativeTheme.background)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button { route = .stories } label: {
                            Text("精选").font(.body.weight(.semibold)).foregroundStyle(NativeTheme.accent)
                        }.accessibilityIdentifier("smart-highlights")
                        Menu {
                            Button { route = .manual } label: { Label("手动整理到相册", systemImage: "rectangle.stack.badge.plus") }
                            Button { route = .duplicates } label: { Label("疑似重复", systemImage: "rectangle.on.rectangle") }
                            Button { route = .people } label: { Label("核对和更正记录", systemImage: "person.crop.circle.badge.checkmark") }
                            Button { route = .settings } label: { Label("自动整理设置", systemImage: "slider.horizontal.3") }
                        } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                            .accessibilityLabel("更多整理工具").accessibilityIdentifier("smart-more")
                    }
                }
                .navigationDestination(isPresented: Binding(get: { route != nil }, set: { if !$0 { route = nil } })) {
                    destination
                }
                .fullScreenCover(item: $run) { request in
                    NativeIdentityCheck(store: store, run: request, deferSubject: { skipped.insert($0) }, onUpdated: onUpdated)
                }
                .onChange(of: scenePhase) { phase in
                    guard phase == .active, refreshed, !store.busy, route == nil, run == nil, entry == nil else { return }
                    Task { if records { await highlights.loadHistory() } else { await store.load() } }
                }
                .task {
                    guard !refreshed, !store.busy else { return }
                    await store.load(reset: true)
                    if !Task.isCancelled { refreshed = true }
                }
            } else { Text("请使用管理员账号整理照片。") }
        }
        .navigationTitle("整理")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .tint(NativeTheme.accent)
    }

    @ViewBuilder private var destination: some View {
        switch route {
        case .manual: NativeCurationView(session: store.session, onUpdated: refresh)
        case .duplicates: NativeDuplicateReviewView(session: store.session, onUpdated: refresh)
        case .people: NativeMemoryReviewView(session: store.session, includeReviewed: records, onUpdated: refresh)
        case .automatic: NativeMemoryReviewView(session: store.session, tab: .organization, includeReviewed: true, onUpdated: refresh)
        case .settings: NativeOrganizationSettingsView(session: store.session)
        case .stories:
            NativeHighlightList(store: highlights, profiles: store.profiles, onSaved: {
                records = true
                route = nil
                onUpdated()
            })
        case nil: EmptyView()
        }
    }

    private func tab(_ value: Bool, label: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { records = value }
        } label: {
            Text(label).font(.body.weight(records == value ? .bold : .medium))
                .foregroundStyle(records == value ? Color.primary : NativeTheme.secondaryText)
                .padding(.horizontal, 4).frame(minHeight: 48)
                .overlay(alignment: .bottom) { if records == value { Capsule().fill(NativeTheme.accent).frame(height: 3) } }
        }
        .accessibilityAddTraits(records == value ? .isSelected : [])
        .accessibilityIdentifier(value ? "smart-history" : "smart-pending")
    }

    private func refresh() {
        onUpdated()
        Task { if !store.busy { await store.load(reset: true) } }
    }

    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                link("人物与宠物", detail: "查看已确认的照片，改正选错的人或宠物", symbol: "person.2", to: .people)
                Divider()
                link("自动整理记录", detail: "查看、更正或撤回自动整理的结果", symbol: "clock.arrow.circlepath", to: .automatic)
                Divider()
                NativeSavedHighlights(store: highlights, open: { entry = $0 })
            }.padding(18)
        }
        .task { await highlights.loadHistory() }
        .refreshable { await highlights.loadHistory() }
        .sheet(item: $entry) { diary in
            NativeDiaryPreview(session: store.session, initial: diary, profiles: store.profiles, onChanged: {
                onUpdated()
                Task { await highlights.loadHistory() }
            })
        }
    }

    private func link(_ title: String, detail: String, symbol: String, to value: Destination) -> some View {
        Button { route = value } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(NativeTheme.accent).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
            }.frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var pending: some View {
        let parts = SmartReviewGroup.organize(store.subjects.filter { !skipped.contains($0.id) })
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Color.clear.frame(height: 0).id("review-start")
                    if store.busy { ProgressView("正在整理…").frame(maxWidth: .infinity) }
                    if !store.error.isEmpty || stale {
                        Text(stale ? "识别结果有变化，请刷新后再核对。" : store.error)
                            .foregroundStyle(NativeTheme.inputError)
                        Button("重新加载") { Task { stale = false; await store.load() } }.buttonStyle(NativeActionStyle())
                    }
                    if !store.notice.isEmpty {
                        HStack {
                            Text(store.notice).font(.subheadline).foregroundStyle(NativeTheme.accent)
                            Spacer()
                            Button("查看记录") { records = true }.font(.subheadline.bold()).frame(minHeight: 44)
                        }
                    }
                    ForEach(parts.groups) { group in
                        NativeReviewCard(store: store, group: group, excluded: $excluded, overrideID: $overrides[group.id], open: { start in
                            run = ReviewRun(subjects: group.members, start: start, preferred: overrides[group.id], continuous: false)
                        }, later: { skipped.formUnion(group.members.map(\.id)) }, confirm: { selected, profile in
                            Task {
                                if await store.confirmPending(selected, as: profile) { onUpdated() }
                                else if store.error.isEmpty { stale = true }
                                proxy.scrollTo("review-start", anchor: .top)
                            }
                        })
                        Divider()
                    }
                    if !parts.singles.isEmpty { singles(parts.singles) }
                    if parts.groups.isEmpty && parts.singles.isEmpty && !store.busy && store.error.isEmpty {
                        emptyReview
                    }
                    if !deferred.isEmpty {
                        Button("继续核对已跳过的 \(deferred.count) 项") { skipped = [] }
                            .frame(minHeight: 44).accessibilityIdentifier("smart-resume")
                    }
                    if !store.history.isEmpty || store.nextCursor != nil {
                        HStack {
                            ForEach([false, true], id: \.self) { next in
                                Button(next ? "下一页" : "上一页") {
                                    Task {
                                        await store.page(next: next)
                                        proxy.scrollTo("review-start", anchor: .top)
                                    }
                                }.buttonStyle(NativeActionStyle()).disabled(next ? store.nextCursor == nil : store.history.isEmpty)
                                if !next { Spacer() }
                            }
                        }
                    }
                    Divider()
                    link("为你精选", detail: "按日期和场景分组，从连拍中挑出喜欢的一张", symbol: "sparkles", to: .stories)
                    link("疑似重复", detail: "对比相似照片和视频，确认后再决定如何处理", symbol: "rectangle.on.rectangle", to: .duplicates)
                    link("手动整理到相册", detail: "一次选多张，也可以加入多个家人相册", symbol: "rectangle.stack.badge.plus", to: .manual)
                    link("自动整理设置", detail: "选择哪些家人和宠物可以自动归类", symbol: "slider.horizontal.3", to: .settings)
                }
                .disabled(store.busy)
                .padding(.horizontal, 16).padding(.bottom, 32)
            }.refreshable { if !store.busy { stale = false; await store.load(reset: true) } }
        }
    }

    @ViewBuilder private var emptyReview: some View {
        let unchecked = max(store.faces?.unanalysed_media ?? 0, store.pets?.unanalysed_media ?? 0)
        VStack(spacing: 10) {
            Image(systemName: deferred.isEmpty ? "checkmark.circle" : "clock").font(.largeTitle).foregroundStyle(NativeTheme.accent)
            Text(!deferred.isEmpty ? "其余的留到稍后" : count > 0 ? "这页已核对完" : "暂无待确认的照片").font(.headline)
            if unchecked > 0 || store.faces?.enabled == false || store.faces?.ready == false {
                Button("查看识别进度和设置") { route = .people }.frame(minHeight: 44)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 22)
    }

    private func singles(_ subjects: [MemoryReviewSubject]) -> some View {
        let columns = Array(NativeAlbumPhoto.columns(for: typeSize).prefix(max(2, subjects.count)))
        return VStack(alignment: .leading, spacing: 10) {
            Button { run = ReviewRun(subjects: subjects, start: subjects[0].id) } label: {
                HStack {
                    Text(subjects.count == 1 ? "这张需要看一下" : "这 \(subjects.count) 项需要看一下").font(.title3.bold())
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("smart-check-singles")
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(subjects.prefix(6)) { subject in
                    Button { run = ReviewRun(subjects: subjects, start: subject.id) } label: {
                        SmartReviewPhoto(store: store, subject: subject)
                            .overlay(alignment: .bottomTrailing) {
                                if subjects.count > 6 && subjects[5].id == subject.id {
                                    Text("+\(subjects.count - 6)").font(.headline).foregroundStyle(.white)
                                        .padding(6).background(.black.opacity(0.65), in: Capsule()).padding(6)
                                }
                            }
                    }.buttonStyle(.plain).accessibilityLabel("核对\(subject.kind == .face ? "人物" : "宠物")，\(subject.media.label)")
                        .accessibilityIdentifier("smart-single-\(subject.id)")
                }
            }
        }
    }
}

struct SmartPhotoToggle: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(isOn ? NativeTheme.accent : .black.opacity(0.32))
                Circle().strokeBorder(Color.white, lineWidth: 2)
                if isOn { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(NativeTheme.onAccent) }
            }
            .frame(width: 24, height: 24).shadow(color: .black.opacity(0.35), radius: 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isOn)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(isOn ? "已选择" : "未选择")
    }
}

private struct SmartReviewPhoto: View {
    let store: NativeMemoryReviewStore
    let subject: MemoryReviewSubject
    var body: some View {
        NativeAlbumPhoto(session: store.session, item: subject.media, file: subject.media.primary, showsFavorite: false)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .bottomLeading) {
                if subject.kind == .pet || subject.media.media_type == "video" ||
                    store.subjects.contains(where: { $0.mediaID == subject.mediaID && $0.id != subject.id }) {
                    MemoryReviewThumbnail(source: subject.thumbnail, width: 36, height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 1.5)).padding(5)
                }
            }
    }
}

private struct NativeReviewCard: View {
    @ObservedObject var store: NativeMemoryReviewStore
    let group: SmartReviewGroup
    @Binding var excluded: Set<String>
    @Binding var overrideID: Int?
    let open: (String) -> Void
    let later: () -> Void
    let confirm: ([MemoryReviewSubject], Int) -> Void
    @State private var changeProfile = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var pet: Bool { group.members.first?.kind == .pet }
    private var profiles: [UploadProfile] { pet ? store.dogs : store.people }
    private var profile: UploadProfile? { profiles.first { $0.id == (overrideID ?? group.suggestion?.child_id) } }
    private var selected: [MemoryReviewSubject] { group.members.filter { !excluded.contains($0.id) } }
    private var subtitle: String {
        let days = Set(group.members.map(\.media.day))
        let places = Set(group.members.compactMap { $0.media.location_name ?? NativeHighlight.label($0.media) }.filter { !$0.isEmpty })
        let day = days.count > 1 ? "\(days.count) 天" : smartDay(days.first ?? "")
        return [day, places.count == 1 ? places.first : nil].compactMap { $0 }.joined(separator: " · ")
    }
    private var unit: String { group.members.contains { $0.media.media_type == "video" } ? "项" : "张" }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                if let profile {
                    SmartPortrait(session: store.session, profile: profile, candidates: group.members.first?.candidates ?? [], size: 53)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.map { "这 \(group.members.count) \(unit)里都有\($0.displayName)吗？" } ?? "这 \(group.members.count) \(unit)是同一个人吗？")
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(subtitle).font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                }
                Spacer(minLength: 0)
                Button(pet ? "换宠物" : profile == nil ? "选人" : "换人") { changeProfile = true }
                    .font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("smart-change-profile")
            }
            LazyVGrid(columns: NativeAlbumPhoto.columns(for: typeSize), spacing: 3) {
                ForEach(group.members) { subject in
                    let included = !excluded.contains(subject.id)
                    ZStack(alignment: .topTrailing) {
                        Button { open(subject.id) } label: {
                            SmartReviewPhoto(store: store, subject: subject).opacity(included ? 1 : 0.55)
                        }
                        .buttonStyle(.plain).accessibilityLabel("放大核对，\(subject.media.label)")
                        .accessibilityIdentifier("smart-open-\(subject.id)")
                        SmartPhotoToggle(isOn: included) {
                            if included { excluded.insert(subject.id) } else { excluded.remove(subject.id) }
                        }
                        .accessibilityLabel("\(included ? "取消选择" : "选择")，\(subject.media.label)")
                        .accessibilityIdentifier("smart-toggle-\(subject.id)")
                    }
                }
            }
            HStack(spacing: 18) {
                Button("稍后", action: later).buttonStyle(NativeActionStyle(kind: .quiet)).accessibilityIdentifier("smart-later")
                Button {
                    if let profile { confirm(selected, profile.id) } else { changeProfile = true }
                } label: {
                    Text(profile.map { "加入\($0.displayName)相册 · \(selected.count) \(unit)" } ?? "选择家人")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(NativeActionStyle(kind: .primary))
                .disabled(selected.isEmpty || store.busy).accessibilityIdentifier("smart-confirm-group")
            }
        }
        .sheet(isPresented: $changeProfile) {
            SmartProfileSelection(session: store.session, pet: pet, profiles: profiles, current: profile?.id,
                                  candidates: group.members.first?.candidates ?? []) { overrideID = $0 }
        }
    }
}

func smartDay(_ key: String) -> String {
    let parts = key.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return key }
    let year = Calendar.current.component(.year, from: Date()) == parts[0] ? "" : "\(parts[0])年"
    return "\(year)\(parts[1])月\(parts[2])日"
}

private struct SmartPortrait: View {
    let session: NativeSession
    let profile: UploadProfile
    let candidates: [MemoryMatchCandidate]
    let size: CGFloat
    var body: some View {
        Group {
            if let thumb = candidates.first(where: { $0.child_id == profile.id })?.reference_thumbnail, !thumb.isEmpty {
                MemoryReviewThumbnail(source: thumb, width: size, height: size).clipShape(Circle())
            } else {
                NativeFamilyAvatar(session: session, mediaID: profile.avatar_media_id, name: profile.displayName,
                                   pet: profile.isPet, color: profile.portraitColor, size: size)
            }
        }.accessibilityHidden(true)
    }
}

private struct SmartProfileSelection: View {
    let session: NativeSession
    let pet: Bool
    let profiles: [UploadProfile]
    let current: Int?
    let candidates: [MemoryMatchCandidate]
    let choose: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if profiles.isEmpty { Text(pet ? "请先在家人资料里添加狗狗。" : "请先在家人资料里添加人物。") }
                ForEach(profiles.filter { query.isEmpty || ($0.label + $0.name).localizedCaseInsensitiveContains(query) }) { profile in
                    Button {
                        choose(profile.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            SmartPortrait(session: session, profile: profile, candidates: candidates, size: 44)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.displayName).foregroundStyle(.primary)
                                Text(profile.portraitSubtitle).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if current == profile.id { Image(systemName: "checkmark").foregroundStyle(NativeTheme.accent) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("smart-profile-\(profile.id)")
                }
            }
            .searchable(text: $query, prompt: "搜索名字或昵称")
            .navigationTitle(pet ? "选择宠物" : "选择人物").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }
}

struct SmartMediaPreview: View {
    let session: NativeSession
    let item: NativeTimelineItem
    var faceBox: [Double]? = nil

    var body: some View {
        GeometryReader { frame in
            if let file = item.primary {
                let video = item.media_type == "video"
                NativeMediaImage(session: session, mediaID: item.id, fileID: file.id,
                                 purpose: video ? "thumbnail" : "preview", contentMode: .fit)
                    .frame(width: frame.size.width, height: frame.size.height)
                    .overlay {
                        if video {
                            Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 2)
                        } else if let rect = focus(in: frame.size) {
                            RoundedRectangle(cornerRadius: 12).stroke(.white, lineWidth: 2.5)
                                .shadow(color: .black.opacity(0.45), radius: 2)
                                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        }
                    }.clipped()
            } else { Image(systemName: "photo").frame(width: frame.size.width, height: frame.size.height) }
        }
    }

    private func focus(in area: CGSize) -> CGRect? {
        guard let box = faceBox, box.count == 4, let w = item.width, w > 0, let h = item.height, h > 0,
              box.allSatisfy({ (0...1).contains($0) }), box[2] > 0, box[3] > 0 else { return nil }
        let scale = min(area.width / CGFloat(w), area.height / CGFloat(h))
        let width = scale * CGFloat(w), height = scale * CGFloat(h)
        let bounds = CGRect(x: (area.width - width) / 2, y: (area.height - height) / 2, width: width, height: height)
        return CGRect(x: bounds.minX + box[0] * width, y: bounds.minY + box[1] * height,
                      width: box[2] * width, height: box[3] * height).insetBy(dx: -4, dy: -4).intersection(bounds)
    }
}

struct SmartFilmstrip: View {
    let session: NativeSession
    let items: [NativeTimelineItem]
    let index: Int
    let choose: (Int) -> Void
    var crops: [String] = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { i in
                        Button { choose(i) } label: {
                            NativeAlbumPhoto(session: session, item: items[i], file: items[i].primary, showsFavorite: false)
                                .frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(alignment: .bottomLeading) {
                                    if crops.indices.contains(i) && !crops[i].isEmpty {
                                        MemoryReviewThumbnail(source: crops[i], width: 26, height: 26).padding(1)
                                    }
                                }
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(i == index ? NativeTheme.accent : .clear, lineWidth: 2))
                        }.buttonStyle(.plain).id(i)
                        .accessibilityLabel("第 \(i + 1) 项").accessibilityAddTraits(index == i ? .isSelected : [])
                        .accessibilityIdentifier("smart-strip-\(i)")
                    }
                }.padding(.horizontal, 14)
            }.frame(height: 66)
            .onAppear { proxy.scrollTo(index, anchor: .center) }
            .onChange(of: index) { proxy.scrollTo($0, anchor: .center) }
        }
    }
}

private struct NativeIdentityCheck: View {
    @ObservedObject var store: NativeMemoryReviewStore
    let run: ReviewRun
    let deferSubject: (String) -> Void
    let onUpdated: () -> Void
    @State private var current: String
    @State private var remaining: [MemoryReviewSubject]
    @State private var savedNotice = ""
    @State private var choices: [String: Int] = [:]
    @State private var picking = false
    @State private var preview: MemoryReviewSubject?
    @State private var message = ""
    @State private var working = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: NativeMemoryReviewStore, run: ReviewRun, deferSubject: @escaping (String) -> Void, onUpdated: @escaping () -> Void) {
        self.store = store
        self.run = run
        self.deferSubject = deferSubject
        self.onUpdated = onUpdated
        _current = State(initialValue: run.start)
        _remaining = State(initialValue: run.subjects)
    }

    private var index: Int { remaining.firstIndex { $0.id == current } ?? 0 }
    private var subject: MemoryReviewSubject { remaining[index] }
    private var pet: Bool { subject.kind == .pet }
    private var profiles: [UploadProfile] { pet ? store.dogs : store.people }
    private var selected: UploadProfile? {
        profiles.first { $0.id == (choices[current] ?? run.preferred ?? subject.candidates.first?.child_id) }
    }
    private var suggestions: [UploadProfile] {
        var list = subject.candidates.compactMap { candidate in profiles.first { $0.id == candidate.child_id } }
        if let selected, !list.contains(where: { $0.id == selected.id }) { list.insert(selected, at: 0) }
        if list.isEmpty { list = Array(profiles.prefix(3)) }
        return list
    }

    var body: some View {
        NavigationStack {
            GeometryReader { frame in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        TabView(selection: $current) {
                            ForEach(remaining) { item in
                                Button { preview = item } label: {
                                    SmartMediaPreview(session: store.session, item: item.media, faceBox: item.box)
                                }.buttonStyle(.plain).accessibilityLabel("查看原图或播放视频")
                                    .tag(item.id)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: max(238, frame.size.height - (remaining.count > 1 ? 255 : 180)))
                        HStack {
                            if pet || subject.box == nil || subject.media.media_type == "video" || subject.media.width == nil || subject.media.height == nil {
                                MemoryReviewThumbnail(source: subject.thumbnail, width: 50, height: 50)
                            }
                            Text(selected.map { "这是\($0.displayName)吗？" } ?? (pet ? "这是哪只宠物？" : "这是谁？"))
                                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        }.padding(.horizontal, 18)
                        candidates
                        if remaining.count > 1 {
                            SmartFilmstrip(session: store.session, items: remaining.map(\.media), index: index,
                                choose: { current = remaining[$0].id },
                                crops: remaining.map { item in
                                    remaining.contains { $0.id != item.id && $0.mediaID == item.mediaID } ? item.thumbnail : ""
                                })
                        }
                    }
                }
            }
            .disabled(working)
            .safeAreaInset(edge: .bottom) { actions }
            .navigationTitle(pet ? "核对宠物" : "核对人物").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Label("整理", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                        .disabled(working).accessibilityIdentifier("smart-back")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Text("\(run.subjects.count - remaining.count + index + 1) / \(run.subjects.count)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .onChange(of: current) { _ in message = "" }
            .sheet(isPresented: $picking) {
                SmartProfileSelection(session: store.session, pet: pet, profiles: profiles, current: selected?.id,
                                      candidates: subject.candidates) { choices[current] = $0 }
            }
            .fullScreenCover(item: $preview) { target in
                NativeMediaCollection(session: store.session, initial: target.media, items: [target.media], profiles: store.profiles,
                    onSaved: reload, onDeleted: { _ in preview = nil; reload() }, initialPlaybackSeconds: target.seconds)
            }
        }.tint(NativeTheme.accent).interactiveDismissDisabled(working)
    }

    private func reload() {
        onUpdated()
        Task { await store.load(); dismiss() }
    }

    private var candidates: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(suggestions) { profile in
                    let picked = profile.id == selected?.id
                    Button { choices[current] = profile.id } label: {
                        VStack(spacing: 6) {
                            SmartPortrait(session: store.session, profile: profile, candidates: subject.candidates, size: 72)
                                .padding(4)
                                .overlay(Circle().strokeBorder(picked ? NativeTheme.accent : .clear, lineWidth: 2.5))
                                .overlay(alignment: .bottomTrailing) {
                                    if picked {
                                        Image(systemName: "checkmark.circle.fill").font(.title2)
                                            .symbolRenderingMode(.palette).foregroundStyle(NativeTheme.onAccent, NativeTheme.accent)
                                            .background(NativeTheme.onAccent, in: Circle())
                                    }
                                }
                            Text(profile.displayName).font(.subheadline.weight(picked ? .bold : .regular))
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(picked ? .isSelected : [])
                        .accessibilityIdentifier("smart-candidate-\(profile.id)")
                }
                Button { picking = true } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "plus").font(.title).foregroundStyle(NativeTheme.accent)
                            .frame(width: 72, height: 72).background(Color(.secondarySystemBackground), in: Circle()).padding(4)
                        Text(pet ? "其他宠物" : "其他人").font(.subheadline)
                    }
                }.buttonStyle(.plain).accessibilityIdentifier("smart-other")
            }.padding(.horizontal, 16)
        }
    }

    private var actions: some View {
        VStack(spacing: 6) {
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(NativeTheme.inputError) }
            else if !savedNotice.isEmpty { Text(savedNotice).font(.footnote).foregroundStyle(NativeTheme.accent).accessibilityIdentifier("smart-next-notice") }
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            layout {
                Button("不确定") { advance(skipping: true) }
                    .buttonStyle(NativeActionStyle(kind: .quiet)).accessibilityIdentifier("smart-uncertain")
                Button {
                    if let selected { apply(selected.id) } else { picking = true }
                } label: {
                    Text(working ? "正在保存…" : selected.map { "确认是\($0.displayName)" } ?? (pet ? "选择宠物" : "选择人物"))
                        .frame(maxWidth: .infinity)
                }.buttonStyle(NativeActionStyle(kind: .primary)).accessibilityIdentifier("smart-confirm-one")
            }.disabled(working || store.busy)
        }.padding(.horizontal, 16).padding(.vertical, 10).background(NativeTheme.background)
    }

    private func advance(skipping: Bool) {
        if skipping { deferSubject(current) }
        guard skipping || (run.continuous && store.error.isEmpty) else { dismiss(); return }
        let live = Dictionary(uniqueKeysWithValues: store.subjects.filter(\.canConfirmInBatch).map { ($0.id, $0) })
        let tail = remaining.dropFirst(index + 1).compactMap { old -> MemoryReviewSubject? in
            guard let fresh = live[old.id] else { return nil }
            if case .pet(let dog, _) = old, case .pet(let updated, _) = fresh,
               dog.selection_key != updated.selection_key { return nil }
            return fresh
        }
        guard let next = tail.first else { dismiss(); return }
        savedNotice = skipping ? "" : store.notice
        remaining = tail
        current = next.id
    }

    private func apply(_ profileID: Int) {
        let target = subject
        working = true
        message = ""
        Task {
            defer { working = false }
            if await store.confirmPending([target], as: profileID) {
                onUpdated()
                advance(skipping: false)
            } else {
                message = store.error.isEmpty ? "识别结果已经变化，请返回整理刷新。" : store.error
            }
        }
    }
}
