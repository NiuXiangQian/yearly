import SwiftUI

struct NativeAccountsView: View {
    @StateObject private var store: NativeAccountsStore
    @State private var editing: NativeManagedUser?
    @State private var creating = false
    init(session: NativeSession) { _store = StateObject(wrappedValue: NativeAccountsStore(session: session)) }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("家庭成员与权限", systemImage: "checkmark.shield")
                        .font(.headline)
                        .foregroundStyle(NativeTheme.accent)
                        .accessibilityAddTraits(.isHeader)
                    Text("普通账号编辑自己的内容，管理员管理全部内容与账号。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 8)
            }
            Section("家庭账号 · \(store.users.count)") {
                ForEach(store.users) { user in
                    Button { editing = user } label: {
                        HStack(spacing: 12) {
                            Image(systemName: user.role == "admin" ? "person.badge.shield.checkmark" : "person.crop.circle")
                                .font(.system(size: 20)).foregroundStyle(NativeTheme.accent)
                                .frame(width: 44, height: 44)
                                .background(NativeTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(user.displayName).foregroundStyle(.primary)
                                if user.displayName != user.username { Text(user.username).font(.caption).foregroundStyle(.secondary) }
                                Text(user.roleLabel + " · " + (user.active ? "启用" : "已停用") + (user.id == store.session.account?.id ? " · 当前账户" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                    if let profile = store.profiles.first(where: { $0.id == user.family_profile_id }) {
                                        Text("关联家人 · \(profile.displayName)").font(.caption).foregroundStyle(.secondary)
                                    }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).padding(.vertical, 4).accessibilityLabel("编辑账户 \(user.displayName)")
                }
                if store.loading { ProgressView("正在读取账户…") }
                if !store.error.isEmpty {
                    Text(store.error).foregroundStyle(.red)
                    Button("重新加载") { Task { await store.load() } }
                }
            }
            Section {
                NavigationLink { NativeAuditView(session: store.session, resourceType: "sys_user") } label: {
                    Label("账户修改日志", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .scrollContentBackground(.hidden).background(NativeTheme.background)
        .navigationTitle("账号管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: {
                    Label("创建账号", systemImage: "person.badge.plus")
                }
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(item: $editing) { user in NativeAccountEditor(store: store, existing: user).tint(NativeTheme.accent) }
        .sheet(isPresented: $creating) { NativeAccountEditor(store: store, existing: nil).tint(NativeTheme.accent) }
    }

    private func reload() async {
        async let users: Void = store.load()
        async let profiles: Void = store.loadProfiles()
        _ = await (users, profiles)
    }
}

private struct NativeAccountEditor: View {
    @ObservedObject var store: NativeAccountsStore
    let existing: NativeManagedUser?
    @NativeDismiss private var dismiss
    @State private var username: String
    @State private var nickname: String
    @State private var password = ""
    @State private var role: String
    @State private var active: Bool
    @State private var familyProfileID: Int?
    @State private var busy = false
    @State private var error = ""

    init(store: NativeAccountsStore, existing: NativeManagedUser?) {
        self.store = store; self.existing = existing
        _username = State(initialValue: existing?.username ?? "")
        _nickname = State(initialValue: existing?.nickname ?? "")
        _role = State(initialValue: existing?.role ?? "member")
        _active = State(initialValue: existing?.active ?? true)
        _familyProfileID = State(initialValue: existing?.family_profile_id)
    }
    private var currentAccount: Bool { existing?.id == store.session.account?.id }
    private var valid: Bool {
        NativeAccountValidation.username(username) == nil &&
        nickname.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count <= 80 &&
        NativeAccountValidation.password(password, optional: existing != nil) == nil
    }
    private var availableProfiles: [UploadProfile] {
        let linked = Set(store.users.filter { $0.id != existing?.id }.compactMap(\.family_profile_id))
        return store.profiles.filter { !linked.contains($0.id) }
    }
    private var familyProfilePicker: some View {
        NavigationLink {
            NativeProfilePicker(
                title: "关联家人档案", session: store.session, profiles: availableProfiles,
                selection: Binding(get: { familyProfileID.map { [$0] } ?? [] }, set: { familyProfileID = $0.first }),
                shortcuts: [.init(title: "不关联", symbol: "person.crop.circle.badge.minus",
                                  selected: { familyProfileID == nil }, action: { familyProfileID = nil })],
                singleSelection: true, showsDone: false,
                hint: "每个家人档案可以关联一个账号。", loading: store.profilesLoading,
                error: store.profilesError, retry: { Task { await store.loadProfiles() } }
            )
        } label: {
            NativeSettingsLabel(title: "关联家人档案", symbol: "person.2",
                                detail: store.profiles.first { $0.id == familyProfileID }?.displayName
                                    ?? (familyProfileID == nil ? "未关联" : "已关联"))
        }
        .accessibilityIdentifier("account-family-profile")
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("账户信息") {
                    NativeFormField(
                        title: "昵称", hint: "留空则显示用户名。",
                        error: nickname.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 80
                            ? "昵称最多 80 个字符。" : nil
                    ) {
                        TextField("", text: $nickname).textContentType(.nickname)
                    }
                    NativeFormField(
                        title: "用户名", hint: "可使用文字、数字、下划线、点、@ 和短横线。",
                        error: username.isEmpty ? nil : NativeAccountValidation.username(username)
                    ) {
                        TextField("", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    NativeFormField(
                        title: existing == nil ? "初始密码" : "新密码",
                        hint: existing == nil ? "密码须为 12 至 256 个字符。" : "12 至 256 个字符，留空沿用当前密码。",
                        error: password.isEmpty ? nil : NativeAccountValidation.password(password)
                    ) {
                        SecureField("", text: $password).textContentType(.newPassword)
                    }
                    Picker("角色", selection: $role) {
                        Text("普通账户").tag("member")
                        Text("管理员").tag("admin")
                        if existing?.role == "viewer" { Text("只读访客").tag("viewer") }
                    }.disabled(currentAccount)
                    if existing != nil { Toggle("启用账户", isOn: $active).disabled(currentAccount) }
                }
                Section {
                    familyProfilePicker
                } footer: {
                    Text("关联后，这个账号可以在时间线一键查看包含自己的回忆。")
                }
                Section {
                    Text("修改用户名、角色或密码，以及停用账户后，该账户需要重新登录。角色变更会撤销已有分享。当前管理员保留自身管理权限。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let existing {
                        NavigationLink("查看此账户的修改日志") {
                            NativeAuditView(session: store.session, resourceType: "sys_user", resourceID: String(existing.id))
                        }
                    }
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
                if busy { ProgressView("正在保存账户…") }
            }
            .disabled(busy)
            .scrollContentBackground(.hidden).background(NativeTheme.background)
            .navigationTitle(existing == nil ? "创建账号" : "编辑账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        busy = true; error = ""
                        Task {
                            do {
                                try await store.save(existing: existing, username: username, nickname: nickname,
                                                     password: password, role: role, active: active, familyProfileID: familyProfileID)
                                password = ""
                                dismiss()
                            } catch { self.error = friendly(error) }
                            busy = false
                        }
                    }.buttonStyle(NativeActionStyle(kind: .primary, compact: true)).disabled(busy || !valid)
                }
            }
            .nativeInteractiveDismissDisabled(busy)
        }
    }
}

struct NativePasswordView: View {
    @ObservedObject var session: NativeSession
    @NativeDismiss private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var error = ""
    var body: some View {
        Form {
            Section("修改密码") {
                NativeFormField(title: "当前密码") {
                    SecureField("", text: $current).textContentType(.password)
                }
                NativeFormField(
                    title: "新密码", hint: "密码须为 12 至 256 个字符。",
                    error: new.isEmpty ? nil : NativeAccountValidation.password(new)
                ) {
                    SecureField("", text: $new).textContentType(.newPassword)
                }
                NativeFormField(
                    title: "确认新密码",
                    error: !confirmation.isEmpty && confirmation != new ? "两次输入的新密码不一致。" : nil
                ) {
                    SecureField("", text: $confirmation).textContentType(.newPassword)
                }
                Button("更新密码并重新登录") {
                    busy = true; error = ""
                    Task {
                        do {
                            try await session.changePassword(current: current, new: new)
                            current = ""; new = ""; confirmation = ""
                            dismiss()
                        } catch { self.error = friendly(error) }
                        busy = false
                    }
                }.buttonStyle(NativeActionStyle(kind: .primary))
                .disabled(current.isEmpty || NativeAccountValidation.password(new) != nil || confirmation != new)
            }
            Section { Text("保存后，此账户的所有登录会话都会失效。 ").font(.footnote).foregroundStyle(.secondary) }
            if busy { ProgressView("正在更新密码…") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .scrollContentBackground(.hidden).background(NativeTheme.background)
        .navigationTitle("修改密码")
        .navigationBarTitleDisplayMode(.inline)
        .nativeInteractiveDismissDisabled(busy)
    }
}
