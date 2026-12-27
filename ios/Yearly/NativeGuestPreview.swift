import SwiftUI
import AVKit

struct NativeGuestPreview: View {
    let session: NativeSession
    let endpoint: String
    let bodyData: () throws -> [String: Any]
    let hours: Int
    let useAI: Bool
    let proceed: (String) async -> String
    @State private var pages: NativeGuestPages?
    @State private var viewing = false
    @State private var fullScreen = false
    @State private var busy = false
    @State private var error = ""
    @State private var retryIndex: Int?
    @State private var recentlyViewed: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    private var compactHeight: Bool { heightClass == .compact || typeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            if let pages {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            summary(pages.response)
                            grid(pages)
                        }
                        .frame(maxWidth: 500)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .simultaneousGesture(pageSwipe(pages))
                    .onChange(of: viewing) { showing in
                        if !showing {
                            recentlyViewed = pages.index
                            scroll.scrollTo(pages.index)
                        }
                    }
                }
                .id(pages.page)
                if pages.pageCount > 1 {
                    pageControls(pages)
                }
            } else if busy {
                ProgressView("正在获取分享内容…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
            if !error.isEmpty {
                recovery
            } else if let pages {
                confirmation(pages)
            }
        }
        .navigationTitle("访客预览").navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $viewing, onDismiss: { fullScreen = false }) {
            if let pages, let item = pages.slot(pages.index) {
                detail(pages, item: item)
            }
        }
        .task { if pages == nil && error.isEmpty { await load(0) } }
    }

    private func summary(_ page: NativeGuestPage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    totals(page).fixedSize()
                    Spacer(minLength: 8)
                    validity.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) { totals(page); validity }
            }
            Text(page.dynamic
                 ? "链接尚未创建。持链接者无需登录，新加入且符合条件的内容也会展示。"
                 : "链接尚未创建。持链接者无需登录，仅可查看仍允许分享的所选影像。")
                .font(.footnote).foregroundStyle(NativeTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if useAI && compactHeight { disclosure }
        }
        .padding(.horizontal, 5)
    }

    private func totals(_ page: NativeGuestPage) -> some View {
        Text("\(page.media_count) 项影像 · \(page.event_count) 篇日记")
            .font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var validity: some View {
        Text("有效 \(hours) 小时").font(.footnote).foregroundStyle(NativeTheme.secondaryText)
    }

    private func grid(_ page: NativeGuestPages) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3),
                                 count: typeSize.isAccessibilitySize ? 3 : 4), spacing: 3) {
            ForEach(page.range, id: \.self) { index in
                if let row = page.slot(index)?.entry {
                    NativeGuestTile(session: session, entry: row)
                        .overlay {
                            if recentlyViewed == index {
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(NativeTheme.accent, lineWidth: 3)
                            }
                        }
                        // A drag ending inside the same tile must not also open it.
                        .onTapGesture { open(index) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(["第 \(index + 1) 项", row.typeName, row.day, row.title]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，"))
                        .accessibilityAction { open(index) }
                        .accessibilityIdentifier("share-preview-item-\(index + 1)")
                        .id(index)
                }
            }
        }
        .disabled(busy || (!error.isEmpty && retryIndex == nil))
    }

    private func open(_ index: Int) {
        guard !busy, error.isEmpty || retryIndex != nil, pages?.selectIfLoaded(index) == true else { return }
        retryIndex = nil
        error = ""
        viewing = true
    }

    private func pageSwipe(_ page: NativeGuestPages) -> some Gesture {
        DragGesture(minimumDistance: 12).onEnded { gesture in
            let delta = gesture.translation
            guard gesture.startLocation.x > 22, abs(delta.width) > 48,
                  abs(delta.width) > abs(delta.height) * 1.75 else { return }
            move(to: (page.page + (delta.width < 0 ? 1 : -1)) * NativeGuestPages.pageSize)
        }
    }

    private func pageChoices(_ pages: NativeGuestPages, in numbers: Range<Int>) -> some View {
        ForEach(numbers, id: \.self) { number in
            let range = pages.range(for: number)
            Button {
                move(to: range.lowerBound)
            } label: {
                let text = "第 \(range.lowerBound + 1)–\(range.upperBound) 项"
                if number == pages.page { Label(text, systemImage: "checkmark") }
                else { Text(text) }
            }
        }
    }

    private func pageControls(_ page: NativeGuestPages) -> some View {
        HStack(spacing: 0) {
            pageButton("backward.end.fill", "第一页", 0, page)
            pageButton("chevron.left", "上一页", page.page - 1, page)
            Menu {
                if page.pageCount <= 10 {
                    pageChoices(page, in: 0..<page.pageCount)
                } else {
                    ForEach(Array(stride(from: 0, to: page.pageCount, by: 10)), id: \.self) { first in
                        let end = min(first + 10, page.pageCount)
                        let startItem = page.range(for: first).lowerBound + 1
                        let endItem = page.range(for: end - 1).upperBound
                        Menu("第 \(startItem)–\(endItem) 项") { pageChoices(page, in: first..<end) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if busy { ProgressView().controlSize(.small) }
                    else {
                        Text("\(page.range.lowerBound + 1)–\(page.range.upperBound) / \(page.total)")
                            .font(.subheadline.weight(.medium)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.72)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("跳到指定页")
            .accessibilityValue("第 \(page.page + 1) 页，共 \(page.pageCount) 页")
            .accessibilityIdentifier("share-preview-pages")
            pageButton("chevron.right", "下一页", page.page + 1, page)
            pageButton("forward.end.fill", "最后一页", page.pageCount - 1, page)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: 480)
        .padding(.horizontal, 10)
        .overlay(alignment: .top) { Divider() }
        .tint(NativeTheme.accent)
        .disabled(busy || (!error.isEmpty && retryIndex == nil))
    }

    private func pageButton(_ symbol: String, _ name: String, _ target: Int, _ page: NativeGuestPages) -> some View {
        Button { move(to: target * NativeGuestPages.pageSize) } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .disabled(target == page.page || !(0..<page.pageCount).contains(target))
    }

    private var disclosure: some View {
        Text(NativeShareCardCopyField.disclosure).font(.caption)
            .foregroundStyle(NativeTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func confirmation(_ pages: NativeGuestPages) -> some View {
        VStack(spacing: 6) {
            if useAI && !compactHeight { disclosure }
            Button {
                guard !busy else { return }
                busy = true
                Task {
                    error = await proceed(pages.response.revision)
                    busy = false
                }
            } label: {
                Text(useAI ? "确认范围，生成卡片文案" : "确认范围，创建链接")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(NativeActionStyle(kind: .primary))
            .disabled(busy)
        }
        .frame(maxWidth: 500)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var recovery: some View {
        VStack(spacing: 6) {
            Text(error).font(.footnote).foregroundStyle(NativeTheme.inputError)
            Button(retryIndex == nil ? "重新预览" : "重试加载") {
                if let retryIndex { move(to: retryIndex) }
                else {
                    pages = nil
                    Task { await load(0) }
                }
            }
            .frame(minHeight: 44).disabled(busy)
        }
        .padding()
    }

    private func detail(_ page: NativeGuestPages, item: NativeGuestPages.Slot) -> some View {
        let before = page.slot(item.id - 1)
        let after = page.slot(item.id + 1)
        let previous: (() -> Void)? = before.map { target in { move(to: target.id) } }
        let next: (() -> Void)? = after.map { target in { move(to: target.id) } }
        return NavigationStack {
            VStack(spacing: 0) {
                NativePreviewPager(item: item, previousItem: before, nextItem: after,
                                   previous: previous, next: next, swipeEnabled: !busy && page.total > 1) { slot, active in
                    if let entry = slot.entry {
                        NativeGuestDetail(session: session, entry: entry, active: active, fullScreen: $fullScreen)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .overlay { if busy { ProgressView().tint(.white) } }
                if !error.isEmpty { recovery }
                if !fullScreen {
                    NativePreviewControls(previous: previous, next: next) {
                        Text("\(item.id + 1) / \(page.total)").font(.subheadline)
                    }.disabled(busy)
                }
            }
            .foregroundStyle(.white).tint(.white)
            .background { Color.black.ignoresSafeArea() }
            .navigationTitle(item.entry?.day ?? item.entry?.typeName ?? "访客预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { viewing = false }.accessibilityIdentifier("share-preview-close")
                }
            }
            .modifier(NativePreviewFullScreen(isFullScreen: $fullScreen, available: item.entry?.kind != "event"))
        }
    }

    private func move(to target: Int) {
        guard !busy, error.isEmpty || retryIndex != nil,
              let page = pages, (0..<page.total).contains(target) else { return }
        recentlyViewed = nil
        retryIndex = nil
        error = ""
        if pages?.selectIfLoaded(target) == true { return }
        Task { await load(target) }
    }

    private func load(_ target: Int) async {
        guard !busy else { return }
        busy = true
        error = ""
        retryIndex = nil
        defer { busy = false }
        let offset = pages?.offset(for: target) ?? 0
        let fromDetail = viewing
        do {
            let result: NativeGuestPage = try await session.post(endpoint + "?offset=\(offset)",
                json: bodyData(), invalidatesLists: false)
            try Task.checkCancellation()
            // Closing the viewer while a neighbouring page loads keeps the last visible item.
            guard !fromDetail || viewing else { return }
            do {
                pages = try NativeGuestPages(result, at: target, replacing: pages)
            } catch {
                viewing = false
                pages = nil
                self.error = friendly(error)
            }
        } catch {
            if !Task.isCancelled && (!fromDetail || viewing) {
                if pages != nil { retryIndex = target }
                self.error = friendly(error)
            }
        }
    }
}

private struct NativeGuestTile: View {
    let session: NativeSession
    let entry: NativeGuestPage.Entry

    var body: some View {
        Color(uiColor: .secondarySystemBackground).aspectRatio(1, contentMode: .fit)
            .overlay {
                if entry.kind == "event" {
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: "book.closed.fill").foregroundStyle(NativeTheme.accent)
                        Text(entry.title.isEmpty ? "日记" : entry.title)
                            .lineLimit(2).font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(8)
                    .background(NativeTheme.accent.opacity(0.07))
                } else if let file = entry.thumbnail_file_id {
                    NativeMediaImage(session: session, mediaID: entry.id, fileID: file, contentMode: .fill, showsStatus: false)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if entry.media_type == "video" || entry.media_type == "live_photo" {
                    Image(systemName: entry.media_type == "video" ? "play.fill" : "livephoto")
                        .font(.caption2.bold()).foregroundStyle(.white)
                        .padding(5).background(.black.opacity(0.64), in: Circle()).padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
    }
}

private struct NativeGuestDetail: View {
    let session: NativeSession
    let entry: NativeGuestPage.Entry
    let active: Bool
    @Binding var fullScreen: Bool
    @State private var systemFullScreen = false
    @State private var playing = false
    @State private var player: AVPlayer?
    @State private var playbackError = ""

    var body: some View {
        if entry.kind == "event" {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(entry.title.isEmpty ? "日记" : entry.title).font(.title2.bold())
                    Text(entry.content ?? "").lineSpacing(6)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        } else {
            VStack(spacing: 8) {
                ZStack {
                    if let player, active {
                        NativePreviewVideo(player: player, showsControls: true, loopVideo: entry.media_type == "video",
                                           systemFullScreen: $systemFullScreen)
                    } else if let file = entry.thumbnail_file_id {
                        NativeMediaImage(session: session, mediaID: entry.id, fileID: file,
                            purpose: entry.media_type == "video" ? "thumbnail" : "preview",
                            background: .black, showsStatus: active, preloadsThumbnail: !active)
                            .onTapGesture { if entry.media_type == "photo" { fullScreen.toggle() } }
                        if playing { ProgressView().tint(.white) }
                    } else {
                        Text("影像预览暂时不可用")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if (!fullScreen || player == nil) && (entry.media_type == "video" || entry.media_type == "live_photo") {
                    Button {
                        if playing { stop() }
                        else { playing = true }
                    } label: {
                        Label(playing ? "返回静态画面" : entry.media_type == "video" ? "播放视频" : "播放实况照片",
                              systemImage: playing ? "photo" : "play.fill")
                            .font(.subheadline).frame(minHeight: 44)
                    }
                    if !playbackError.isEmpty { Text(playbackError).font(.caption) }
                }
                if !fullScreen && (!entry.title.isEmpty || entry.child_ages?.isEmpty == false) {
                    ScrollView {
                        VStack(spacing: 4) {
                            if !entry.title.isEmpty { Text(entry.title).font(.headline) }
                            if let ages = entry.child_ages {
                                Text(ages.map { $0.name + " · " + $0.age }.joined(separator: "  "))
                                    .font(.subheadline)
                            }
                        }
                        .multilineTextAlignment(.center).padding(.horizontal, 16)
                    }
                    .frame(maxHeight: 88)
                }
            }
            .task(id: playing && active) {
                guard active && playing else { stop(); return }
                if player == nil { await play() }
            }
            .onDisappear { if !systemFullScreen { stop() } }
        }
    }

    private func stop() {
        player?.pause()
        player = nil
        playing = false
    }

    private func play() async {
        playbackError = ""
        do {
            var fileID = entry.thumbnail_file_id
            if entry.media_type == "live_photo" {
                let media: NativeTimelineItem = try await session.get("/media/\(entry.id)")
                fileID = media.motion?.id
            }
            guard let fileID else { throw UploadFailure(message: "暂时没有可播放的预览。") }
            let resource = try await session.previewResource(mediaID: entry.id, fileID: fileID,
                                                              purpose: "preview", waitForReady: true)
            try Task.checkCancellation()
            guard let raw = resource.url, let url = AppConfiguration.httpsURL(raw) else {
                throw UploadFailure(message: "视频预览暂时不可用，请重试。")
            }
            let value = AVPlayer(url: url)
            player = value
            value.play()
        } catch {
            if !Task.isCancelled { stop(); playbackError = friendly(error) }
        }
    }
}
