import SwiftUI

struct NativeFamilyNotes: View {
    private struct Note: Decodable, Identifiable {
        let id: Int
        let author, text, created_at: String
        let can_edit: Bool
    }
    private struct Page: Decodable {
        let items: [Note]
        let next_cursor: Int?
    }
    @ObservedObject var session: NativeSession
    let mediaID: Int
    @Environment(\.dismiss) private var dismiss
    @State private var notes: [Note] = []
    @State private var editing: Int?
    @State private var draft = ""
    @State private var busy = false
    @State private var error = ""
    @State private var cursor: Int?
    @FocusState private var writing: Bool
    private var path: String { "/family/media/\(mediaID)/notes" }
    private var key: String { "note-draft|\(session.cacheScope ?? "")|\(mediaID)" }

    var body: some View {
        NavigationStack {
            List {
                if session.canEdit {
                    Section {
                        TextField("还记得当时发生了什么？", text: $draft, axis: .vertical)
                            .lineLimit(3...10).focused($writing).disabled(busy)
                        HStack {
                            Text("\(draft.unicodeScalars.count)/500").foregroundStyle(.secondary)
                            Spacer()
                            if editing != nil {
                                Button("取消修改") { reset() }.disabled(busy)
                            }
                            Button(editing == nil ? "写下补记" : "保存修改") { Task { await save() } }
                                .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.unicodeScalars.count > 500)
                        }.buttonStyle(.borderless)
                    } footer: { Text("能查看这项影像的家人也能看到补记。分享链接不包含补记。新补记的草稿保留在本机。") }
                }
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red)
                    Button("重新加载补记") { Task { await load() } }.disabled(busy)
                }
                if busy { ProgressView() }
                else if notes.isEmpty && error.isEmpty { Text("暂时没有补记").foregroundStyle(.secondary) }
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(note.author).font(.headline)
                            Text(String(note.created_at.prefix(10))).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if session.canEdit && note.can_edit {
                                Button("修改") { editing = note.id; draft = note.text; writing = true }
                                    .buttonStyle(.borderless).disabled(busy || editing != nil)
                            }
                        }
                        Text(note.text).textSelection(.enabled)
                    }.padding(.vertical, 4)
                }
                if cursor != nil { Button("更早的补记") { Task { await load(more: true) } }.disabled(busy) }
            }
            .navigationTitle("家人补记").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
            .task { reset(); await load() }
            .onChange(of: draft) { value in
                guard session.canEdit, editing == nil else { return }
                UserDefaults.standard.set(String(value.prefix(500)), forKey: key)
            }
        }
    }

    private func reset() {
        editing = nil
        draft = UserDefaults.standard.string(forKey: key) ?? ""
        writing = false
    }

    private func load(more: Bool = false) async {
        busy = true; error = ""
        defer { busy = false }
        do {
            let page: Page = try await session.get(path + (more ? "?before=\(cursor ?? 0)" : ""), refresh: true)
            notes = (more ? notes : []) + page.items
            cursor = page.next_cursor
        } catch { if !Task.isCancelled { self.error = friendly(error) } }
    }

    private func save() async {
        busy = true; error = ""
        defer { busy = false }
        do {
            let url = path + (editing.map { "/\($0)" } ?? "")
            try await session.write(url, method: editing == nil ? "POST" : "PUT", json: ["text": draft])
            if editing == nil { UserDefaults.standard.removeObject(forKey: key) }
            reset()
            await load()
        } catch { self.error = friendly(error) }
    }
}

struct NativeFamilyHealth: View {
    private struct Health: Decodable {
        struct Check: Decodable { let at: String; let count: Int }
        let complete, pending: Int
        let bytes: Int64
        let checks: [String: Check]
    }
    @ObservedObject var session: NativeSession
    @State private var health: Health?
    @State private var error = ""
    var body: some View {
        List {
            if !error.isEmpty {
                Text(error).foregroundStyle(.red)
                Button("重试") { Task { await load() } }
            } else if let health {
                Section("影像文件") {
                    LabeledContent("已完成", value: "\(health.complete) 个")
                    LabeledContent("未完成", value: "\(health.pending) 个")
                    LabeledContent("合计", value: ByteCountFormatter.string(fromByteCount: health.bytes, countStyle: .file))
                }
                Section {
                    ForEach(["backup", "verify"], id: \.self) { key in
                        LabeledContent(key == "backup" ? "最近备份" : "最近完整性校验") {
                            if let check = health.checks[key] {
                                VStack(alignment: .trailing) {
                                    Text(String(check.at.prefix(16)).replacingOccurrences(of: "T", with: " ") + " UTC")
                                    Text("\(check.count) 个文件").font(.footnote)
                                }
                            } else { Text("暂无成功记录") }
                        }
                    }
                } footer: { Text("这里只显示服务端工具完成的检查，未检查的文件无法确认完整性。") }
            } else { ProgressView() }
        }.navigationTitle("存储与备份").task { await load() }.refreshable { await load() }
    }
    private func load() async {
        error = ""
        do { health = try await session.get("/family/health", refresh: true) }
        catch { if !Task.isCancelled { self.error = friendly(error) } }
    }
}
