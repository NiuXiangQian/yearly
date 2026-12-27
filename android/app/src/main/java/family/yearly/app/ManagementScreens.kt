package family.yearly.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import org.json.JSONObject
import kotlinx.coroutines.CancellationException

@Composable
fun FamilyScreen(model: AppModel, navigate: (Destination) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    LaunchedEffect(Unit) {
        model.run {
            model.api.refreshAccount()
            model.profiles = model.api.getArray("/children", true).map(::Profile)
        }
    }
    val sections = listOf(
        "家人" to model.profiles.filter { it.type != "pet" && it.raw.text("status") != "archived" },
        "宠物" to model.profiles.filter { it.type == "pet" && it.raw.text("status") != "archived" },
        "已归档" to model.profiles.filter { it.raw.text("status") == "archived" },
    )
    fun openAlbum(profile: Profile) {
        navigate(Destination("profile-album", raw = profile.raw, ids = setOf(profile.id)))
    }
    Column(Modifier.fillMaxSize()) {
        AlbumHeading("家人") {
            TextButton({ navigate(Destination("ages")) }) { Text("同龄对比") }
            IconButton({
                model.run { model.api.refreshAccount(); model.profiles = model.api.getArray("/children", true).map(::Profile) }
            }) { Icon(Icons.Outlined.Refresh, "刷新家人资料") }
            if (account?.canWrite == true) IconButton({ navigate(Destination("profile")) }) {
                Icon(Icons.Outlined.PersonAdd, "添加家人或宠物")
            }
        }
        LazyColumn(contentPadding = PaddingValues(horizontal = 18.dp, vertical = 8.dp)) {
            if (model.profiles.isNotEmpty()) item {
                val me = model.profiles.firstOrNull { it.id == account?.familyProfileId && it.type != "pet" }
                if (me != null) {
                    FilledTonalButton({ openAlbum(me) }, Modifier.fillMaxWidth().heightIn(min = 52.dp), shape = MaterialTheme.shapes.small) {
                        Icon(Icons.Outlined.Collections, null)
                        Spacer(Modifier.width(8.dp))
                        Text("有我的回忆 · " + me.label)
                    }
                } else if (account?.familyProfileId == null) Text("让管理员为账号关联家人档案，就能直接查看有你的回忆。",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (model.profiles.isEmpty() && !model.busy && model.error.isBlank()) {
                item { EmptyState("还没有家人或宠物资料") }
            }
            sections.forEach { (title, profiles) ->
                if (profiles.isNotEmpty()) {
                    item(key = title) {
                        Text(title, Modifier.padding(top = 22.dp, bottom = 8.dp),
                            style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                    }
                    items(profiles, key = { it.id }) { profile ->
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Row(
                                Modifier.weight(1f).clickable(role = Role.Button, onClickLabel = "查看相册") {
                                    openAlbum(profile)
                                }.padding(vertical = 12.dp),
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                FamilyPortrait(model, profile, Modifier.size(60.dp), CircleShape)
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(profile.label, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                                    Text(profile.summary, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                Icon(Icons.Outlined.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            TextButton({ navigate(Destination("profile-detail", raw = profile.raw)) }) { Text("档案") }
                        }
                        HorizontalDivider(Modifier.padding(start = 72.dp), color = MaterialTheme.colorScheme.outlineVariant)
                    }
                }
            }
        }
    }
}

@Composable
internal fun FamilyPortrait(
    model: AppModel, profile: Profile, modifier: Modifier,
    shape: androidx.compose.ui.graphics.Shape = MaterialTheme.shapes.medium,
    avatarId: Int? = profile.avatar,
) {
    Surface(modifier, shape = shape, color = MaterialTheme.colorScheme.primaryContainer) {
        Box(contentAlignment = Alignment.Center) {
            Text(profile.label.take(1), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onPrimaryContainer)
            avatarId?.let { id ->
                val avatar by produceState<Memory?>(null, id, model.api.scope, model.revision) {
                    value = null
                    try {
                        value = Memory(model.api.getObject("/media/$id"))
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // The person's initial remains visible until a portrait is available.
                    }
                }
                avatar?.let { PreviewImage(model.api, it, Modifier.matchParentSize(), showBadge = false) }
            }
        }
    }
}

@Composable
fun FamilyDetailScreen(
    model: AppModel, raw: JSONObject, close: () -> Unit, navigate: (Destination) -> Unit, showTimeline: (Int, String) -> Unit,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val profile = model.profiles.firstOrNull { it.id == raw.getInt("id") } ?: Profile(raw)
    var milestones by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize()) {
        PageBar("档案详情", close, actions = {
            if (account?.canEdit(profile.raw) == true)
                IconButton({ navigate(Destination("profile", raw = profile.raw)) }) { Icon(Icons.Outlined.Edit, "编辑资料") }
        })
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                FamilyPortrait(model, profile, Modifier.size(94.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(profile.label, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
                    Text(profile.summary, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    val age = profile.age(java.time.LocalDate.now().toString())
                    if (age.isNotBlank()) Text(age, style = MaterialTheme.typography.bodySmall)
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Button({ showTimeline(profile.id, "") }, Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    shape = MaterialTheme.shapes.small) {
                    ProfileActionLabel(Icons.Outlined.PhotoLibrary, "查看时间线")
                }
                if ((profile.type == "child" || profile.raw.text("relationship") == "孩子") &&
                    profile.birthday.isNotEmpty() && profile.raw.optBoolean("growth_enabled") && profile.raw.text("status") == "active") {
                    FilledTonalButton({ navigate(Destination("ages", raw = profile.raw)) },
                        Modifier.fillMaxWidth().heightIn(min = 48.dp), shape = MaterialTheme.shapes.small) {
                        ProfileActionLabel(Icons.Outlined.Cake, "按年龄看 · 同龄对比", "按年龄看\n同龄对比")
                    }
                }
            }
            SettingsGroup("基本资料") {
                listOf(
                    "姓名" to profile.name.takeIf { it != profile.label }.orEmpty(),
                    "家庭关系" to profile.raw.text("relationship"),
                    "物种" to profile.raw.text("species"), "品种" to profile.raw.text("breed"),
                    "性别" to profile.raw.text("gender"), "出生日期" to profile.birthday,
                    "出生时刻" to profile.raw.text("birth_time"),
                ).filter { it.second.isNotBlank() }.forEach { (label, value) ->
                    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp, horizontal = 4.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text(label, Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(value)
                    }
                }
            }
            if (profile.description.isNotBlank()) SettingsGroup("简介") {
                Text(profile.description, Modifier.padding(8.dp))
            }
            SettingsGroup("记录") {
                if (profile.raw.optBoolean("growth_enabled", true)) {
                    SettingsAction("成长里程碑", "", Icons.Outlined.Flag) { milestones = true }
                    HorizontalDivider()
                }
                SettingsAction("修改记录", "", Icons.Outlined.History) {
                    navigate(Destination("audit", raw = json("id" to profile.id), resource = "child"))
                }
            }
        }
    }
    if (milestones) MilestoneDialog(model, profile, close = { milestones = false }) { day ->
        milestones = false
        showTimeline(profile.id, day)
    }
}

@Composable
private fun ProfileActionLabel(icon: ImageVector, title: String, stackedTitle: String = title) {
    val iconSize = 20.dp
    val gap = 8.dp
    val textWidth = rememberTextMeasurer().measure(title, style = LocalTextStyle.current, softWrap = false).size.width
    BoxWithConstraints(contentAlignment = Alignment.Center) {
        val labelWidth = with(LocalDensity.current) { textWidth.toDp() }
        if (labelWidth + iconSize + gap <= maxWidth) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(gap)) {
                Icon(icon, null, Modifier.size(iconSize))
                Text(title)
            }
        } else {
            Text(if (labelWidth <= maxWidth) title else stackedTitle, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun MilestoneDialog(model: AppModel, profile: Profile, close: () -> Unit, showTimeline: (String) -> Unit) {
    var rows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(profile.id) {
        try {
            rows = model.api.getArray("/children/${profile.id}/milestones")
        } catch (failure: Exception) {
            error = failure.message.orEmpty()
        }
    }
    AlertDialog(
        onDismissRequest = close,
        title = { Text("${profile.label}的里程碑") },
        text = {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (error.isNotBlank())
                    item { Text(error, color = MaterialTheme.colorScheme.error) }
                items(rows) { milestone ->
                    TextButton({ showTimeline(milestone.text("date")) }) {
                        Text("${milestone.text("title")} · ${milestone.text("date")}")
                    }
                }
            }
        },
        confirmButton = { TextButton(close) { Text("完成") } },
    )
}

@Composable
fun SettingsScreen(model: AppModel, theme: String, navigate: (Destination) -> Unit) {
    val observed by model.api.account.collectAsStateWithLifecycle()
    val account = observed ?: return
    val profile = model.profiles.firstOrNull { it.id == account.familyProfileId && it.type != "pet" }
    var logout by remember { mutableStateOf(false) }
    val accountScope = model.api.scope
    LaunchedEffect(accountScope) {
        try {
            model.api.refreshAccount()
            if (model.api.account.value?.familyProfileId != null) {
                val profiles = model.api.getArray("/children", refresh = true).map(::Profile)
                if (model.api.scope == accountScope) model.profiles = profiles
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Cached account information is still useful when the site is unreachable.
        }
    }
    Column(Modifier.fillMaxSize()) {
        AlbumHeading("我的")
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Surface(shape = MaterialTheme.shapes.medium) {
                Column {
                    Row(Modifier.fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        if (profile != null) {
                            FamilyPortrait(model, profile, Modifier.size(64.dp))
                        } else {
                            Surface(Modifier.size(64.dp), shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.background) {
                                Box(contentAlignment = Alignment.Center) {
                                    Text(account.displayName.take(1).ifEmpty { "家" }, style = MaterialTheme.typography.headlineMedium,
                                        fontFamily = FontFamily.Serif, color = MaterialTheme.colorScheme.primary)
                                }
                            }
                        }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(account.displayName, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Serif)
                            Text("${account.roleLabel} · ID ${account.id}", color = MaterialTheme.colorScheme.primary,
                                style = MaterialTheme.typography.labelLarge)
                        }
                    }
                    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                    Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("关联家人档案", Modifier.weight(1f))
                        Text(profile?.label ?: if (account.familyProfileId == null) "未关联" else "已关联",
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (profile != null) {
                        HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                        SettingsAction("更换家人头像", "", Icons.Outlined.AccountCircle) {
                            navigate(Destination("own-family-avatar", raw = profile.raw))
                        }
                    }
                }
            }
            SettingsGroup("管理与记录") {
                SettingsAction("批次查询", "", Icons.Outlined.Layers) { navigate(Destination("batches")) }
                if (account.admin) {
                    HorizontalDivider()
                    SettingsAction("智能整理", "核对家人与宠物 · 挑选照片 · 整理记录", Icons.Outlined.AutoAwesome) { navigate(Destination("assistant")) }
                    HorizontalDivider()
                    SettingsAction("存储与备份", "", Icons.Outlined.Storage) { navigate(Destination("health")) }
                    HorizontalDivider()
                    SettingsAction("账号管理", "", Icons.Outlined.ManageAccounts) { navigate(Destination("accounts")) }
                }
                HorizontalDivider()
                SettingsAction("修改记录", "", Icons.Outlined.History) { navigate(Destination("audit")) }
                if (account.canWrite) {
                    HorizontalDivider()
                    SettingsAction("分享管理", "", Icons.Outlined.Link) { navigate(Destination("shares")) }
                }
            }
            SettingsGroup("安全与设置") {
                SettingsAction("主题", appearanceOptions.getValue(theme), Icons.Outlined.Contrast) { navigate(Destination("theme")) }
                HorizontalDivider()
                SettingsAction("修改密码", "", Icons.Outlined.Lock) { navigate(Destination("password")) }
                HorizontalDivider()
                SettingsAction("站点与关于", model.api.site?.host.orEmpty(), Icons.Outlined.Language) { navigate(Destination("site")) }
            }
            OutlinedButton({ logout = true }, Modifier.fillMaxWidth().heightIn(min = 48.dp), shape = MaterialTheme.shapes.small,
                colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("退出登录") }
        }
    }
    if (logout) ConfirmDialog("退出登录", "未完成的上传将暂停并保留在本机。", "退出登录", { logout = false }) {
        logout = false
        model.run {
            model.uploads.pauseAll()
            model.api.logout()
        }
    }
}

private val appearanceOptions = linkedMapOf("system" to "跟随系统", "light" to "浅色", "dark" to "深色")

@Composable
fun AppearanceScreen(theme: String, close: () -> Unit, change: (String) -> Unit) {
    Column(Modifier.fillMaxSize()) {
        PageBar("主题", close)
        Surface(Modifier.fillMaxWidth().padding(16.dp), shape = MaterialTheme.shapes.medium) {
            Column(Modifier.selectableGroup()) {
                appearanceOptions.entries.forEachIndexed { index, (value, title) ->
                    if (index > 0) HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp)
                        .selectable(theme == value, role = Role.RadioButton) { change(value) }.padding(horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(title, Modifier.weight(1f))
                        if (theme == value) Icon(Icons.Outlined.Check, null, tint = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
    }
}

@Composable
fun SettingsGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (title.isNotEmpty()) Text(title, Modifier.padding(horizontal = 4.dp), color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.labelLarge)
        Surface(Modifier.fillMaxWidth(), shape = MaterialTheme.shapes.medium) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 4.dp), content = content)
        }
    }
}

@Composable
fun SettingsAction(title: String, detail: String, icon: ImageVector, action: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).clickable(role = Role.Button, onClick = action).padding(vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Surface(Modifier.size(38.dp), shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.primary.copy(alpha = .09f)) {
            Box(contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary) }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            if (detail.isNotBlank()) Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Icon(Icons.Outlined.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
    }
}

@Composable
fun AccountsScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    var users by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    LaunchedEffect(model.revision) { model.run { users = model.api.getArray("/users", true) } }
    Column {
        PageBar(
            "账户管理",
            close,
            actions = {
                IconButton({ navigate(Destination("account")) }) {
                    Icon(Icons.Outlined.PersonAdd, "新建账户")
                }
            },
        )
        LazyColumn(
            contentPadding = PaddingValues(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            items(users, key = { it.getInt("id") }) { user ->
                ListItem(
                    headlineContent = { Text(user.text("nickname").ifBlank { user.text("username") }) },
                    supportingContent = {
                        Text(
                            "${when (user.text("role")) { "admin" -> "管理员"
 "member" -> "普通账户"
 else -> "只读访客" }} · ${if (user.optBoolean("active")) "已启用" else "已停用"}"
                        )
                    },
                    trailingContent = {
                        TextButton({ navigate(Destination("account", raw = user)) }) { Text("管理") }
                    },
                )
                HorizontalDivider()
            }
        }
    }
}

@Composable
fun AccountEditor(model: AppModel, existing: JSONObject?, close: () -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    var username by remember { mutableStateOf(existing?.text("username").orEmpty()) }
    var nickname by remember { mutableStateOf(existing?.text("nickname").orEmpty()) }
    var profileId by remember { mutableStateOf(existing?.optionalInt("family_profile_id")) }
    var password by remember { mutableStateOf("") }
    var role by remember { mutableStateOf(existing?.text("role") ?: "member") }
    var active by remember { mutableStateOf(existing?.optBoolean("active") ?: true) }
    val self = existing?.getInt("id") == account?.id
    FormPage(
        if (existing == null) "新建账户" else "编辑账号",
        close,
        enabled = username.isNotBlank() && (existing != null && password.isEmpty() || password.length >= 12),
        onSave = {
            val body = json("username" to username, "nickname" to nickname.trim(),
                "password" to password.ifBlank { null }, "role" to role)
            if (existing == null) {
                profileId?.let { body.put("family_profile_id", it) }
                model.change("/users", "POST", body)
            } else {
                body.put("active", active)
                if (profileId != existing.optionalInt("family_profile_id"))
                    body.put("family_profile_id", profileId ?: JSONObject.NULL)
                val result = model.change("/users/${existing.getInt("id")}", "PUT", body)
                if (result.optBoolean("reauthenticate")) model.api.expire()
                else if (self) model.api.refreshAccount()
            }
            password = ""
            close()
        },
    ) {
        Field("用户名", username) { username = it }
        Field("昵称", nickname) { nickname = it }
        PeoplePicker(model, setOfNotNull(profileId), profiles = model.profiles.filter { it.type != "pet" },
            title = "关联家人档案", single = true, quickLimit = 4,
            choices = {
                FilterChip(profileId == null, { profileId = null }, label = { Text("不关联") })
            },
        ) { profileId = it.firstOrNull() }
        Field(if (existing == null) "密码（至少 12 位）" else "新密码（留空保留当前密码）", password, password = true) {
            password = it
        }
        Choice(
            "角色",
            role,
            listOf("member" to "普通账户", "admin" to "管理员") +
                if (existing?.text("role") == "viewer") listOf("viewer" to "只读访客") else emptyList(),
            enabled = !self,
        ) {
            role = it
        }
        if (existing != null) ToggleRow("启用账户", active, enabled = !self) { active = it }
        Text("修改用户名、角色或密码，以及停用账户，会使该账户的已有登录失效。", style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
fun PasswordScreen(model: AppModel, close: () -> Unit) {
    var old by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    FormPage(
        "修改密码",
        close,
        onSave = {
            check(password == confirmation) { "两次输入的新密码不一致" }
            model.api.write(
                "/auth/password",
                "POST",
                json("old_password" to old, "new_password" to password),
            )
            old = ""
            password = ""
            confirmation = ""
            model.api.expire()
            close()
        },
    ) {
        Field("当前密码", old, password = true) { old = it }
        Field("新密码（至少 12 位）", password, password = true) { password = it }
        Field("再次输入新密码", confirmation, password = true) { confirmation = it }
    }
}

val resourceLabels =
    linkedMapOf(
        "" to "全部类型",
        "media" to "文件",
        "media_batch_setting" to "批次设置",
        "timeline_folder" to "文件夹",
        "child" to "档案",
        "timeline_event" to "日记",
        "timeline_day" to "日期设置",
        "timeline_share" to "分享",
        "sys_user" to "账户",
    )
val fieldLabels =
    mapOf(
        "title" to "标题",
        "name" to "名称",
        "username" to "用户名",
        "role" to "角色",
        "active" to "启用账户",
        "password" to "密码",
        "status" to "状态",
        "share_allowed" to "家人可见",
        "link_share_allowed" to "允许链接分享",
        "hidden" to "仅管理员可见",
        "note" to "批次备注",
        "child_ids" to "人物与宠物",
        "faces" to "人脸确认",
        "media_ids" to "关联影像",
        "folder_id" to "文件夹",
        "timeline_date" to "归档日期",
        "batch_name" to "批次名称",
        "remark" to "备注",
        "content" to "日记内容",
        "sort_order" to "顺序",
        "location_name" to "地点",
        "expires_at" to "有效期",
        "revoked" to "撤销分享",
    )

@Composable
fun AuditScreen(model: AppModel, destination: Destination, close: () -> Unit) {
    var type by remember { mutableStateOf(destination.resource) }
    var page by remember { mutableIntStateOf(1) }
    var rows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var total by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    LaunchedEffect(type, page) {
        loading = true
        error = ""
        try {
            val params = mutableListOf("page" to page.toString())
            if (type.isNotBlank()) params += "resource_type" to type
            destination.raw?.optionalInt("id")?.let { params += "resource_id" to it.toString() }
            val result = model.api.getObject(YearlyApi.query("/audit-logs", params), true)
            rows = if (page == 1) result.objects("items") else rows + result.objects("items")
            total = result.getInt("total")
        } catch (failure: Exception) {
            error = failure.message.orEmpty()
        } finally {
            loading = false
        }
    }
    Column {
        PageBar("修改日志", close)
        if (destination.resource.isBlank())
            Box(Modifier.padding(horizontal = 20.dp)) {
                Choice("内容类型", type, resourceLabels.toList()) {
                    type = it
                    page = 1
                    rows = emptyList()
                }
            }
        if (error.isNotBlank()) ErrorBanner(error)
        LazyColumn(
            contentPadding = PaddingValues(20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            if (rows.isEmpty() && !loading) item { EmptyState("暂无修改记录") }
            items(rows, key = { it.getInt("id") }) { log ->
                Text(
                    "${log.text("actor_name")} · ${resourceLabels[log.text("resource_type")] ?: log.text("resource_type")} #${log.text("resource_id")}",
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    "${when (log.text("action")) { "create" -> "创建"
 "delete" -> "删除"
 else -> "修改" }} · ${log.text("created_at")}",
                    style = MaterialTheme.typography.labelSmall,
                )
                val changes = log.optJSONObject("changes") ?: JSONObject()
                changes.keys().forEach { key ->
                    val change = changes.optJSONObject(key) ?: JSONObject()
                    Text(
                        fieldLabels[key] ?: key,
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary,
                    )
                    if (change.optBoolean("changed") && !change.has("after")) Text("已更新")
                    else
                        Text(
                            "${auditValue(change.opt("before"))} → ${auditValue(change.opt("after"))}",
                            style = MaterialTheme.typography.bodySmall,
                        )
                }
                HorizontalDivider()
            }
            if (rows.size < total)
                item {
                    TextButton({ page++ }, Modifier.fillMaxWidth(), enabled = !loading) {
                        Text("加载更多日志")
                    }
                }
            if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        }
    }
}

fun auditValue(value: Any?): String =
    when (value) {
        null,
        JSONObject.NULL -> "空"
        true -> "是"
        false -> "否"
        else -> value.toString().ifBlank { "空" }
    }

@Composable
fun TrashScreen(model: AppModel, close: () -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    var rows by remember { mutableStateOf<List<Memory>>(emptyList()) }
    var next by remember { mutableStateOf<String?>(null) }
    var cursor by remember { mutableStateOf<String?>(null) }
    var reading by remember { mutableStateOf(true) }
    var total by remember { mutableIntStateOf(0) }
    var preview by remember { mutableStateOf<Memory?>(null) }
    LaunchedEffect(cursor) {
        reading = true
        try {
            val params = TimelineFilter(trash = true).parameters()
            cursor?.let { params += "cursor" to it }
            val result = TimelinePage.parse(model.api.getObject(YearlyApi.query("/timeline", params), true))
            rows = if (cursor == null) result.items else (rows + result.items).distinctBy { it.key }
            next = result.next
            total = result.total
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            model.error = failure.message ?: "无法读取回收站"
        } finally {
            reading = false
        }
    }

    val memory = preview
    if (memory != null) {
        var fullScreen by remember(memory.key) { mutableStateOf(false) }
        androidx.activity.compose.BackHandler { preview = null }
        Column(Modifier.fillMaxSize()) {
            if (!fullScreen) PageBar(memory.label, { preview = null }, closeLabel = "关闭", actions = {
                if (memory.kind == "media") EnterMediaFullScreen { fullScreen = true }
            })
            if (memory.kind == "event") {
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(memory.day, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(memory.raw.text("content"), style = MaterialTheme.typography.bodyLarge)
                }
            } else {
                BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().background(Color.Black)) {
                    MediaCanvas(model.api, memory, true, maxHeight, 0, inTrash = true,
                        onPhotoTap = { fullScreen = !fullScreen }) {}
                    if (fullScreen) ExitMediaFullScreen { fullScreen = false }
                }
            }
            if (!fullScreen && account?.canEdit(memory.raw) == true) {
                Button({
                    model.run {
                        val kind = if (memory.kind == "event") "events" else "media"
                        model.change("/$kind/${memory.id}/restore", "POST")
                        rows = rows.filter { it.key != memory.key }
                        total--
                        preview = null
                    }
                }, Modifier.fillMaxWidth().padding(16.dp), enabled = !model.busy) {
                    Text(if (memory.kind == "event") "恢复日记" else "恢复影像")
                }
            }
        }
        return
    }
    Column {
        PageBar("回收站 · $total 项", close)
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (rows.isEmpty() && !reading) item { EmptyState("回收站是空的") }
            items(rows, key = { it.key }) { item ->
                Surface(onClick = { preview = item }, shape = MaterialTheme.shapes.medium) {
                    Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(item.label, style = MaterialTheme.typography.titleMedium)
                            Text("${item.day} · ${if (item.kind == "event") "日记" else typeLabel(item.type)}",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Icon(Icons.Outlined.ChevronRight, "预览")
                    }
                }
            }
            if (reading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            else if (next != null) item { TextButton({ cursor = next }) { Text("加载更多") } }
        }
    }
}
