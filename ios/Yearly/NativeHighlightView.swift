import SwiftUI

struct NativeHighlightList: View {
    @ObservedObject var store: NativeHighlightStore
    let profiles: [UploadProfile]
    let onSaved: () -> Void
    @State private var loaded = false
    @State private var editing: NativeHighlight?
    @State private var finished = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 19) {
                Text("同一天的照片按拍摄时间、地点和场景分组。你可以换掉推荐，也可以自己加选。")
                    .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                if !store.error.isEmpty {
                    Text(store.error).foregroundStyle(NativeTheme.inputError)
                    Button("重试") { Task { await store.load(more: store.next != nil) } }.buttonStyle(NativeActionStyle())
                }
                if store.plans.isEmpty, !store.loading, loaded, store.error.isEmpty {
                    VStack(spacing: 9) {
                        Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(NativeTheme.accent)
                        Text("这段时间没有新的精选").font(.headline)
                        Text("同一次活动有 3 张以上照片或视频时会推荐，保存过的精选可在整理记录里查看。")
                            .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(NativeTheme.secondaryText)
                    }.frame(maxWidth: .infinity).padding(.vertical, 28)
                }
                ForEach(store.plans) { plan in
                    Button { editing = plan } label: {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(plan.title).font(.title3.bold()).foregroundStyle(.primary)
                                    Text("\(smartDay(plan.day)) · 从 \(plan.shots.count) 项中推荐 \(plan.recommended.count) 项")
                                        .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                                }.multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            LazyVGrid(columns: NativeAlbumPhoto.columns(for: typeSize), spacing: 3) {
                                ForEach(plan.suggested.prefix(3)) { shot in
                                    NativeAlbumPhoto(session: store.session, item: shot.media, file: shot.media.primary, showsFavorite: false)
                                        .clipShape(RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
                                }
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("smart-story-\(plan.id)")
                    Divider()
                }
                if store.loading { ProgressView("正在挑选照片…").frame(maxWidth: .infinity) }
                else if store.next != nil {
                    Button { Task { await store.load(more: true) } } label: {
                        Text("查看更早的照片").frame(maxWidth: .infinity)
                    }.buttonStyle(NativeActionStyle()).accessibilityIdentifier("smart-older")
                }
            }.padding(16)
        }
        .background(NativeTheme.background)
        .navigationTitle("为你精选").navigationBarTitleDisplayMode(.large)
        .task {
            guard !loaded else { return }
            await store.load()
            if !Task.isCancelled { loaded = true }
        }
        .refreshable { await store.load() }
        .fullScreenCover(item: $editing, onDismiss: {
            if finished { finished = false; onSaved() }
        }) { plan in
            NavigationStack {
                NativeHighlightEditor(store: store, story: plan, profiles: profiles, onSaved: {
                    finished = true
                    editing = nil
                })
            }.tint(NativeTheme.accent)
        }
    }
}

struct NativeSavedHighlights: View {
    @ObservedObject var store: NativeHighlightStore
    let open: (NativeTimelineItem) -> Void

    var body: some View {
        Text("精选日记").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        if !store.historyError.isEmpty {
            Text(store.historyError).foregroundStyle(NativeTheme.inputError)
            Button("重试") { Task { await store.loadHistory() } }.buttonStyle(NativeActionStyle())
        }
        if store.saved.isEmpty && !store.loadingHistory && store.historyError.isEmpty {
            Text("保存的精选会出现在这里，也能从相册的对应日期打开。").foregroundStyle(NativeTheme.secondaryText)
        }
        ForEach(store.saved) { entry in
            Button { open(entry) } label: {
                HStack(spacing: 12) {
                    NativeFamilyAvatar(session: store.session, mediaID: entry.cover_media_id, name: "精选",
                                       pet: false, color: NativeTheme.accent, size: 68, cornerRadius: 7)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(entry.label.dropFirst(NativeHighlight.prefix.count))).font(.headline)
                        Text("\(smartDay(entry.day)) · \(entry.media_ids?.count ?? 0) 项 · \(entry.share_allowed == false ? "仅管理员" : "家人可见")")
                            .font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    }.multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("smart-saved-\(entry.id)")
        }
        if store.loadingHistory { ProgressView("正在读取精选…") }
        else if store.nextHistoryPage != nil {
            Button("更早的精选") { Task { await store.loadHistory(more: true) } }.buttonStyle(NativeActionStyle())
        }
    }
}

private struct NativeHighlightEditor: View {
    @ObservedObject var store: NativeHighlightStore
    let story: NativeHighlight
    let profiles: [UploadProfile]
    let onSaved: () -> Void
    private let sets: [Int: [NativeHighlight.Shot]]
    @State private var name: String
    @State private var selection: Set<Int>
    @State private var all = false
    @State private var inspect: NativeHighlight.Shot?
    @State private var saveSheet = false
    @State private var rename = false
    @State private var proposedName = ""
    @State private var saved = false
    @State private var previousSelection: Set<Int>?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    init(store: NativeHighlightStore, story: NativeHighlight, profiles: [UploadProfile], onSaved: @escaping () -> Void) {
        self.store = store
        self.story = story
        self.profiles = profiles
        self.onSaved = onSaved
        sets = Dictionary(grouping: story.shots, by: \.group)
        _selection = State(initialValue: story.recommended)
        _name = State(initialValue: story.title)
    }

    private var visible: [NativeHighlight.Shot] { all ? story.shots : story.shots.filter { selection.contains($0.id) } }
    private var unit: String { story.shots.contains { $0.media.media_type == "video" } ? "项" : "张" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Button { proposedName = name; rename = true } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(name).font(.largeTitle.bold()).multilineTextAlignment(.leading)
                        Image(systemName: "pencil").font(.body).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain).accessibilityLabel("修改名称，\(name)").accessibilityIdentifier("smart-title")
                Text("\(smartDay(story.day)) · 共 \(story.shots.count) \(unit)").font(.subheadline).foregroundStyle(NativeTheme.secondaryText)
                    .padding(.top, -9)
                Picker("照片范围", selection: $all) {
                    Text("精选 \(selection.count)").tag(false)
                    Text("全部 \(story.shots.count)").tag(true)
                }.pickerStyle(.segmented).padding(.bottom, 5).accessibilityIdentifier("smart-scope")
                if visible.isEmpty {
                    Button("去全部照片里挑选") { all = true }.buttonStyle(NativeActionStyle())
                }
                LazyVGrid(columns: NativeAlbumPhoto.columns(for: typeSize), spacing: 3) {
                    ForEach(visible) { shot in cell(shot) }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { dismiss() } label: { Label("返回精选", systemImage: "chevron.left") }
                    .accessibilityIdentifier("smart-back-to-stories")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("修改名称") { proposedName = name; rename = true }
                    Button("撤销上次选片") { if let previousSelection { selection = previousSelection; self.previousSelection = nil } }
                        .disabled(previousSelection == nil)
                    Button("恢复推荐") { replaceSelection(story.recommended) }.disabled(selection == story.recommended)
                    Button("清空已选") { all = true; replaceSelection([]) }.disabled(selection.isEmpty)
                } label: { Text("调整") }.accessibilityIdentifier("smart-adjust")
            }
        }
        .background(NativeTheme.background)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                let remainder = story.shots.count - selection.count
                Text(remainder > 0 ? "其余 \(remainder) \(unit)仍在相册里" : "原片都会保留")
                    .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                Button { saveSheet = true } label: { Text("保存这组精选").frame(maxWidth: .infinity) }
                    .buttonStyle(NativeActionStyle(kind: .primary)).disabled(selection.isEmpty || store.saving)
                    .accessibilityIdentifier("smart-save")
            }.padding(.horizontal, 16).padding(.vertical, 9).background(NativeTheme.background)
        }
        .alert("精选名称", isPresented: $rename) {
            TextField("名称", text: $proposedName)
            Button("取消", role: .cancel) {}
            Button("完成") { name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines) }
                .disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sheet(isPresented: $saveSheet, onDismiss: { if saved { onSaved() } }) {
            NativeHighlightSave(store: store, story: story, selection: selection, name: $name) {
                saved = true
                saveSheet = false
            }
        }
        .fullScreenCover(item: $inspect) { shot in
            let series = sets[shot.group] ?? [shot]
            NativeHighlightComparison(session: store.session, story: story, initial: shot,
                shots: series.count > 1 ? series : visible, isRun: series.count > 1,
                selection: selection, profiles: profiles, update: replaceSelection, changed: {
                    inspect = nil
                    dismiss()
                    Task { await store.load() }
                })
        }
    }

    private func replaceSelection(_ next: Set<Int>) {
        if selection != next { previousSelection = selection; selection = next }
    }

    private func cell(_ shot: NativeHighlight.Shot) -> some View {
        let count = sets[shot.group]?.count ?? 1
        let picked = selection.contains(shot.id)
        return ZStack(alignment: .topTrailing) {
            Button { inspect = shot } label: {
                NativeAlbumPhoto(session: store.session, item: shot.media, file: shot.media.primary, showsFavorite: false)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(alignment: .bottomLeading) {
                        if count > 1 {
                            Label("\(count)", systemImage: "square.stack").font(.caption.bold())
                                .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 4)
                                .background(.black.opacity(0.62), in: Capsule()).padding(5)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(count > 1 ? "比较同组 \(count) 张，\(shot.media.label)" : "查看\(shot.media.label)")
            .accessibilityIdentifier("smart-shot-\(shot.id)")
            if all {
                SmartPhotoToggle(isOn: picked) {
                    replaceSelection(picked ? selection.subtracting([shot.id]) : selection.union([shot.id]))
                }.accessibilityLabel("\(picked ? "移出精选" : "加入精选")，\(shot.media.label)")
                    .accessibilityIdentifier("smart-pick-\(shot.id)")
            }
        }
    }
}

private struct NativeHighlightSave: View {
    @ObservedObject var store: NativeHighlightStore
    let story: NativeHighlight
    let selection: Set<Int>
    @Binding var name: String
    let finish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var allowSharing = false
    @State private var error = ""
    private var locked: Bool { story.shots.contains { selection.contains($0.id) && $0.media.sharingLocked } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("精选名称", text: $name)
                    Text("\(smartDay(story.day)) · \(selection.count) 项").foregroundStyle(.secondary)
                } header: { Text("保存为精选日记") }
                Section {
                    Toggle("家人可见并可通过外链分享", isOn: $allowSharing).disabled(locked || store.saving)
                } footer: {
                    Text(locked ? "已选内容含受限影像，这组精选仅管理员可见。" :
                        allowSharing ? "允许通过分享链接查看，不会自动创建或发送链接。" : "仅管理员可见。保存后仍可在整理记录中编辑。")
                }
                if !error.isEmpty { Text(error).foregroundStyle(NativeTheme.inputError).accessibilityIdentifier("smart-save-error") }
            }
            .navigationTitle("保存精选").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(store.saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(store.saving ? "保存中…" : "保存") {
                        Task {
                            error = ""
                            do {
                                try await store.save(story, selection: selection, name: name, allowSharing: allowSharing)
                                finish()
                            } catch { self.error = friendly(error) }
                        }
                    }.disabled(store.saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("smart-save-confirm")
                }
            }
        }.presentationDetents([.medium, .large]).interactiveDismissDisabled(store.saving)
    }
}

private struct NativeHighlightComparison: View {
    let session: NativeSession
    let story: NativeHighlight
    let initial: NativeHighlight.Shot
    let shots: [NativeHighlight.Shot]
    let isRun: Bool
    let selection: Set<Int>
    let profiles: [UploadProfile]
    let update: (Set<Int>) -> Void
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var location: Int?
    @State private var preview: NativeTimelineItem?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var index: Int { location ?? shots.firstIndex(where: { $0.id == initial.id }) ?? 0 }
    private var shot: NativeHighlight.Shot { shots[index] }
    private var best: Int {
        shots.firstIndex { story.recommended.contains($0.id) }
            ?? shots.indices.max { (shots[$0].score, -shots[$0].id) < (shots[$1].score, -shots[$1].id) } ?? 0
    }
    private var title: String {
        if !isRun { return "查看照片" }
        let hashes = Set(shots.compactMap { $0.media.primary?.sha256 })
        return hashes.count == 1 && hashes.first?.isEmpty == false ? "重复选片" : "连拍选片"
    }

    var body: some View {
        NavigationStack {
            GeometryReader { frame in
                ScrollView {
                    VStack(spacing: 13) {
                        TabView(selection: Binding(get: { index }, set: { location = $0 })) {
                            ForEach(shots.indices, id: \.self) { i in
                                Button { preview = shots[i].media } label: {
                                    SmartMediaPreview(session: session, item: shots[i].media)
                                }.buttonStyle(.plain).accessibilityLabel("查看原图或播放视频").tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: max(230, frame.size.height - 168))
                        VStack(spacing: 5) {
                            if isRun {
                                Button { location = best } label: {
                                    Label("推荐第 \(best + 1) 张", systemImage: "sparkles").font(.title3.bold())
                                }.frame(minHeight: 44).accessibilityIdentifier("smart-recommend")
                                Text(shots[best].reason).foregroundStyle(NativeTheme.secondaryText)
                            } else { Text(shot.reason).font(.headline) }
                        }.multilineTextAlignment(.center)
                        SmartFilmstrip(session: session, items: shots.map(\.media), index: index, choose: { location = $0 })
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Label("只换精选，原片都保留", systemImage: "photo.on.rectangle")
                        .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                    let included = selection.contains(shot.id)
                    Button {
                        if isRun {
                            update(story.replacing(initial, with: shot, in: selection))
                        } else {
                            update(included ? selection.subtracting([shot.id]) : selection.union([shot.id]))
                        }
                        dismiss()
                    } label: {
                        Text(isRun ? "选这张" : included ? "移出精选" : "加入精选").frame(maxWidth: .infinity)
                    }.buttonStyle(NativeActionStyle(kind: .primary)).accessibilityIdentifier("smart-choose")
                }.padding(.horizontal, 16).padding(.vertical, 10).background(NativeTheme.background)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: { Label("精选", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Text("\(index + 1) / \(shots.count)").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .fullScreenCover(item: $preview) { media in
                NativeMediaCollection(session: session, initial: media, items: shots.map(\.media), profiles: profiles,
                                      onSaved: changed, onDeleted: { _ in changed() })
            }
        }.tint(NativeTheme.accent)
    }
}
