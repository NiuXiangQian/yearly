package family.yearly.app

import android.content.Intent
import android.provider.Settings
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

@Composable
private fun FamilyAlertToggle(model: AppModel) {
    val context = LocalContext.current
    val scope = model.api.scope
    var enabled by remember(scope) { mutableStateOf(FamilyAlerts.enabled(context, scope)) }
    var blocked by remember(scope) { mutableStateOf(!FamilyAlerts.canPost(context)) }
    fun refresh() {
        if (scope != model.api.scope) return
        FamilyAlerts.reconcile(context, scope)
        enabled = FamilyAlerts.enabled(context, scope)
        blocked = !FamilyAlerts.canPost(context)
    }
    val settings = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { refresh() }
    fun openSettings() {
        settings.launch(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("系统通知", Modifier.weight(1f))
        Switch(enabled, { value ->
            if (scope == model.api.scope) {
                FamilyAlerts.configure(context, scope, value)
                enabled = FamilyAlerts.enabled(context, scope)
                blocked = !FamilyAlerts.canPost(context)
                if (value && blocked) openSettings()
            }
        })
    }
    if (blocked) TextButton(onClick = ::openSettings) { Text("在系统设置中允许通知") }
    else Text("每批完成后提醒一次，通知会显示上传人和数量。点按可查看这一批。后台检查可能延迟。", style = MaterialTheme.typography.bodySmall)
}

@Composable
fun FamilyList(model: AppModel, destination: Destination, close: (() -> Unit)?, navigate: (Destination) -> Unit) {
    val inbox = destination.page == "inbox"
    val focused = inbox && destination.resource.isNotBlank()
    val recent = destination.page == "recent"
    val favorites = destination.page == "favorites"
    val title = when (destination.page) {
        "inbox" -> if (focused) "本次上传" else "动态"
        "recent" -> "最近加入"
        "selection" -> "本次上传"
        "profile-album" -> Profile(requireNotNull(destination.raw)).label + "的相册"
        "archive" -> "归档位置"
        else -> "我的收藏"
    }
    val feed = destination.album
    val task = rememberCoroutineScope()
    val list = rememberLazyListState()
    val columns = if (androidx.compose.ui.platform.LocalDensity.current.fontScale >= 1.65f) 2 else 3
    var confirmRead by remember { mutableStateOf<List<Int>>(emptyList()) }
    var settings by rememberSaveable { mutableStateOf(false) }
    var expanded by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    val visible = remember(feed.rows, feed.unreadOnly, model.unread) {
        feed.rows.filter {
            (!feed.unreadOnly || it.raw.optBoolean("unread")) &&
                (!favorites || it.raw.optBoolean("is_favorite", true))
        }
    }
    val groups = remember(visible, inbox, recent, favorites) { albumGroups(visible, inbox, recent, favorites) }
    val unread = if (inbox) visible.filter { it.raw.optBoolean("unread") } else emptyList()
    fun open(row: Memory) {
        if (row.kind == "event") navigate(Destination("event", item = row, day = row.day))
        else {
            feed.preparePreview(visible)
            navigate(Destination("media", item = row, collection = visible, albumSource = destination))
        }
    }
    fun refresh() {
        task.launch {
            feed.load(model, destination)
            if (feed.failure.isEmpty()) list.scrollToItem(0)
        }
    }
    fun togglePin(item: Memory) {
        val scope = model.api.scope
        val pinned = item.raw.optBoolean("is_pinned")
        model.run {
            model.api.write("/media/${item.id}/favorite/pin", if (pinned) "DELETE" else "PUT")
            if (scope == model.api.scope) refresh()
        }
    }
    fun changeMode(value: Boolean) {
        feed.filterUnread(value)
        expanded = emptySet()
        task.launch { list.scrollToItem(0) }
    }
    var handledRequest by rememberSaveable { mutableIntStateOf(0) }
    LaunchedEffect(feed.unreadOnly, feed.newestRequest, model.revision) {
        val revealNewest = handledRequest != feed.newestRequest || (inbox && !focused && model.latestNotice > feed.loadedThrough)
        if (revealNewest) {
            handledRequest = feed.newestRequest
            list.scrollToItem(0)
        }
        if (revealNewest || feed.revision != model.revision) {
            feed.load(model, destination)
        }
    }
    if (settings) AlertDialog(
        onDismissRequest = { settings = false },
        title = { Text("上传提醒") },
        text = { Column { FamilyAlertToggle(model) } },
        confirmButton = { TextButton({ settings = false }) { Text("完成") } },
    )
    if (confirmRead.isNotEmpty()) {
        AlertDialog(onDismissRequest = { confirmRead = emptyList() },
            title = { Text("标记当前列表中的 ${confirmRead.size} 项未读通知？") },
            confirmButton = {
                TextButton({
                    val ids = confirmRead
                    confirmRead = emptyList()
                    model.markNoticesRead(ids) { feed.markRead(ids) }
                }) { Text("标为已读") }
            },
            dismissButton = { TextButton({ confirmRead = emptyList() }) { Text("取消") } })
    }
    Column(Modifier.fillMaxSize()) {
        val actions: @Composable RowScope.() -> Unit = {
            if (inbox) {
                TextButton({ confirmRead = unread.mapNotNull { it.raw.optionalInt("notice_id") } },
                    enabled = !feed.loading && unread.isNotEmpty() && !model.busy) { Text("标为已读") }
                IconButton({ settings = true }) { Icon(Icons.Outlined.Notifications, "通知设置") }
            }
            IconButton(::refresh, enabled = !feed.loading) { Icon(Icons.Outlined.Refresh, "刷新") }
        }
        if (close == null) AlbumHeading(title, actions) else PageBar(title, close, actions = actions)
        if (inbox && !focused) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(!feed.unreadOnly, { changeMode(false) }, { Text("全部动态") }, Modifier.weight(1f))
                FilterChip(feed.unreadOnly, { changeMode(true) }, { Text("未读 ${model.unread}") }, Modifier.weight(1f))
            }
            if (!feed.loading && model.latestNotice > feed.loadedThrough) {
                TextButton(feed::showNewest, Modifier.fillMaxWidth()) { Text("有新上传，点按查看") }
            }
        }
        LazyColumn(state = list, contentPadding = PaddingValues(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            if (visible.isEmpty() && !feed.loading && feed.failure.isBlank() && feed.next == null) item {
                EmptyState(when {
                    focused -> "这批影像已不可见，照片可能已删除或权限已更改"
                    feed.unreadOnly -> "动态都看完了"
                    inbox -> "还没有新动态"
                    destination.page == "favorites" -> "点照片下方的爱心，就能在这里找到它"
                    else -> "这里还没有影像"
                })
                if (inbox && !focused) TextButton({
                    if (feed.unreadOnly) changeMode(false) else settings = true
                }, Modifier.fillMaxWidth()) { Text(if (feed.unreadOnly) "查看全部动态" else "设置上传提醒") }
            }
            if (feed.previous != null) item("newer") {
                TextButton({ task.launch { feed.load(model, destination, AlbumLoad.NEWER) } },
                    Modifier.fillMaxWidth(), enabled = !feed.loading) { Text("查看更近的日期") }
            }
            groups.forEach { group ->
                val first = group.items.first()
                val groupUnread = if (inbox) group.items.filter { it.raw.optBoolean("unread") } else emptyList()
                item("header-" + group.key) {
                    Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 10.dp, top = 12.dp, bottom = 5.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        if (inbox) {
                            Column(Modifier.weight(1f)) {
                                Text(feed.batchCaption ?: "${first.uploader} 上传了 ${group.total} 项", style = MaterialTheme.typography.titleMedium)
                                val date = first.uploadedAt?.format(DateTimeFormatter.ofPattern("M月d日 HH:mm")).orEmpty()
                                Text(listOf(date, first.raw.text("batch_name")).filter { it.isNotBlank() }.joinToString(" · "),
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            if (groupUnread.isNotEmpty()) TextButton({ open(groupUnread.first()) }) {
                                val partial = feed.next != null && group.key == groups.last().key && group.items.size < group.total
                                Text(if (partial) "看未读" else "看未读 ${groupUnread.size}")
                            }
                        } else if (favorites && group.key == "pinned") {
                            Icon(Icons.Outlined.PushPin, null, tint = MaterialTheme.colorScheme.primary)
                            Spacer(Modifier.width(6.dp))
                            Text("已置顶", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.primary)
                        } else AlbumDate(group.day, group.items, feed.splitDayAges[group.day])
                    }
                }
                val limit = columns * 3
                val collapsed = inbox && !focused && group.items.size > limit && group.key !in expanded
                val shown = if (collapsed) group.items.take(limit) else group.items
                shown.chunked(columns).forEach { row ->
                    item("row-" + row.first().key) {
                        AlbumGridRow(model.api, row, columns, destination.item?.id, ::open,
                            onPin = if (favorites) ::togglePin else null, pinEnabled = !model.busy && !feed.loading)
                    }
                }
                if (collapsed) item("more-" + group.key) {
                    TextButton({ expanded = expanded + group.key }, Modifier.fillMaxWidth()) { Text("展开其余 ${group.items.size - limit} 项") }
                }
            }
            if (feed.loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            else if (feed.failure.isNotBlank()) item {
                ErrorBanner(feed.failure)
                TextButton({ task.launch { feed.load(model, destination, feed.retry) } }, Modifier.fillMaxWidth()) { Text("重试") }
            } else if (feed.next != null) item("more") {
                LaunchedEffect(feed.next) { task.launch { feed.load(model, destination, AlbumLoad.OLDER) } }
                TextButton({ task.launch { feed.load(model, destination, AlbumLoad.OLDER) } }, Modifier.fillMaxWidth()) {
                    Text(if (focused) "查看更多" else "查看更早的影像")
                }
            }
        }
    }
}

@Composable
fun FamilyNotes(model: AppModel, memory: Memory, close: () -> Unit) {
    val key = model.api.scope + "|" + memory.id
    val preferences = LocalContext.current.getSharedPreferences("family-note-drafts", 0)
    val account by model.api.account.collectAsStateWithLifecycle()
    val canWrite = account?.canWrite == true
    var editing by rememberSaveable(key) { mutableStateOf<Int?>(null) }
    var draft by rememberSaveable(key) { mutableStateOf(preferences.getString(key, "").orEmpty()) }
    var notes by remember { mutableStateOf(emptyList<JSONObject>()) }
    var cursor by remember { mutableStateOf<Int?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    val path = "/family/media/${memory.id}/notes"
    fun load(more: Boolean) {
        model.run {
            val result = model.api.getObject(path + if (more && cursor != null) "?before=$cursor" else "", true)
            notes = (if (more) notes else emptyList()) + result.objects("items")
            cursor = result.optionalInt("next_cursor")
        }
    }
    fun reset() {
        editing = null
        draft = preferences.getString(key, "").orEmpty()
    }
    LaunchedEffect(attempt) { load(false) }
    Column {
        PageBar("家人补记", close, actions = { IconButton({ attempt++ }) { Icon(Icons.Outlined.Refresh, "刷新") } })
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (canWrite) item {
                OutlinedTextField(draft, { text ->
                    if (text.codePointCount(0, text.length) <= 500) {
                        draft = text
                        if (editing == null) preferences.edit().putString(key, text).apply()
                    }
                }, Modifier.fillMaxWidth(), enabled = !model.busy, minLines = 3, label = { Text("当时发生了什么？") })
                Text("对能查看影像的家人可见，分享链接不包含补记。新补记草稿保存在本机。", style = MaterialTheme.typography.bodySmall)
                Row {
                    if (editing != null) TextButton({ reset() }, enabled = !model.busy) { Text("取消修改") }
                    Button({
                        model.run {
                            val id = editing
                            model.api.write(path + (id?.let { "/$it" } ?: ""), if (id == null) "POST" else "PUT",
                                json("text" to draft.trim()), invalidateLists = false)
                            if (id == null) preferences.edit().remove(key).apply()
                            reset(); attempt++
                        }
                    }, enabled = draft.isNotBlank() && !model.busy) { Text(if (editing == null) "写下补记" else "保存修改") }
                }
            }
            if (notes.isEmpty() && !model.busy) item { EmptyState("暂时没有补记") }
            items(notes) { note ->
                Text(note.text("author") + " · " + note.text("created_at").take(10), style = MaterialTheme.typography.labelMedium)
                Text(note.text("text"))
                if (canWrite && note.optBoolean("can_edit")) TextButton({
                    editing = note.getInt("id"); draft = note.text("text")
                }, enabled = editing == null && !model.busy) { Text("修改") }
            }
            if (cursor != null) item { TextButton({ load(true) }, enabled = !model.busy) { Text("更早的补记") } }
        }
    }
}

@Composable
fun ArchiveHealth(model: AppModel, close: () -> Unit) {
    var state by remember { mutableStateOf<JSONObject?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(attempt) { model.run { state = model.api.getObject("/family/health", true) } }
    Column {
        PageBar("存储与备份", close, actions = { IconButton({ attempt++ }) { Icon(Icons.Outlined.Refresh, "刷新") } })
        state?.let { value ->
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Text("已完成 ${value.getInt("complete")} 个文件 · ${byteLabel(value.getLong("bytes"))}")
                Text("未完成 ${value.getInt("pending")} 个文件")
                listOf("backup" to "最近备份", "verify" to "最近完整性校验").forEach { (key, title) ->
                    val check = value.getJSONObject("checks").optJSONObject(key)
                    Text(title + " · " + (check?.let { it.text("at").take(16).replace('T',' ') + " UTC · ${it.getInt("count")} 个文件" } ?: "暂无成功记录"))
                }
                Text("仅显示服务端成功完成的操作，未检查的文件无法确认完整性。", style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
fun RecallScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val today = LocalDate.now()
    val scope = model.api.scope
    var year by rememberSaveable { mutableIntStateOf(today.year) }
    var book by rememberSaveable { mutableStateOf(false) }
    var replacing by rememberSaveable { mutableStateOf("") }
    var settings by remember { mutableStateOf<JSONObject?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var memories by remember { mutableStateOf(emptyList<Memory>()) }
    var offset by remember { mutableStateOf<Int?>(null) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    val job = rememberCoroutineScope()
    val request = "/family/memories?today=$today" + (if (book) "&year=$year" else "") +
        (if (replacing.isNotEmpty()) "&month=${replacing.takeLast(2)}" else "")
    suspend fun load(more: Boolean = false) {
        loading = true; error = ""
        try {
            val prefs = model.api.getObject("/family/preferences", true)
            val page = model.api.getObject(request + (if (more) "&offset=$offset" else ""), true)
            if (model.api.scope != scope) return
            settings = prefs
            memories = ((if (more) memories else emptyList()) + page.objects("items").map(::Memory)).distinctBy { it.id }
            offset = page.optionalInt("next_offset")
        } catch (cancel: CancellationException) { throw cancel }
        catch (failure: Exception) { error = failure.message ?: "加载失败" }
        finally { loading = false }
    }
    fun save(change: JSONObject) {
        if (settings == null || model.busy || loading) return
        model.run {
            if (scope != model.api.scope) return@run
            try {
                model.api.write("/family/preferences", "PATCH", change, invalidateLists = false)
            } catch (failure: ApiFailure) {
                if (failure.status == 409 && scope == model.api.scope) attempt++
                throw failure
            }
            if (scope == model.api.scope) {
                replacing = ""
                attempt++
            }
        }
    }
    fun hide(kind: String, value: Any) = save(json("kind" to kind, "values" to listOf(value), "hidden" to true))
    LaunchedEffect(Unit) { model.loadYears() }
    LaunchedEffect(request, attempt) { memories = emptyList(); offset = null; load() }
    Column {
        PageBar(if (replacing.isNotEmpty()) "选择年册影像" else "家庭回顾", if (replacing.isEmpty()) close else ({ replacing = "" }))
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (replacing.isEmpty()) item {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    FilterChip(!book, { book = false }, { Text("往年这周") }, enabled = !loading)
                    FilterChip(book, { book = true }, { Text("家庭年册") }, enabled = !loading)
                }
                if (book) Choice("年册", year.toString(),
                    (model.availableYears.orEmpty() + today.year).distinct().sortedDescending().map { it.toString() to "$it 年" },
                    enabled = !loading) { year = it.toInt() }
            }
            if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            else if (error.isNotBlank()) item { Text(error); TextButton({ attempt++ }) { Text("重试") } }
            else if (memories.isEmpty()) item { EmptyState(if (settings?.optBoolean("enabled") == false && !book)
                "往年这周已关闭" else "没有可展示的回忆") }
            items(memories, key = { it.key }) { row ->
                var menu by remember { mutableStateOf(false) }
                val diaryId = row.raw.optionalInt("diary_id")
                Text((if (row.raw.optBoolean("time_unknown") || row.raw.isNull("taken_at_local")) "归档于 " else "") + row.day,
                    style = MaterialTheme.typography.labelLarge)
                PreviewImage(model.api, row, Modifier.fillMaxWidth().aspectRatio(4f / 3).clickable {
                    navigate(Destination("media", item = row, collection = memories))
                })
                Text(row.raw.text("diary_title", row.label), style = MaterialTheme.typography.titleMedium)
                if (row.raw.text("diary_excerpt").isNotBlank()) Text(row.raw.text("diary_excerpt"))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (replacing.isNotEmpty()) {
                        Button({
                            save(json("kind" to "cover", "month" to replacing, "media_id" to row.id,
                                "previous_id" to settings?.getJSONObject("covers")?.optionalInt(replacing)))
                        }, enabled = !loading && !model.busy) {
                            Text("选作年册封面")
                        }
                    } else {
                        if (diaryId != null) TextButton({
                            navigate(Destination("event", Memory(json("id" to diaryId, "kind" to "event", "title" to row.raw.text("diary_title")))))
                        }) { Text("看日记") }
                        else if (account?.canWrite == true) TextButton({
                            navigate(Destination("event-edit", ids = setOf(row.id), day = row.day, collection = listOf(row)))
                        }) { Text("写日记") }
                        Spacer(Modifier.weight(1f))
                        if (book) TextButton({ replacing = row.day.take(7) }) { Text("换一张") }
                        Box {
                            IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "回顾偏好") }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem({ Text("不再回顾这张") }, { menu = false; hide("hidden_media", row.id) })
                                DropdownMenuItem({ Text("不再回顾这一天") }, { menu = false; hide("hidden_days", row.day) })
                                row.children.forEach { profile ->
                                    DropdownMenuItem({ Text("不再回顾含${profile.label}的影像") },
                                        { menu = false; hide("hidden_profiles", profile.id) })
                                }
                            }
                        }
                    }
                }
            }
            if (offset != null) item { TextButton({ job.launch { load(true) } }, enabled = !loading) { Text("加载更多") } }
            settings?.let { prefs ->
                if (replacing.isEmpty()) item {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("往年这周", Modifier.weight(1f))
                        Switch(prefs.getBoolean("enabled"), { value -> save(json("kind" to "enabled", "value" to value)) }, enabled = !loading && !model.busy)
                    }
                    listOf("hidden_media" to "影像", "hidden_days" to "日期", "hidden_profiles" to "家人").forEach { (key, title) ->
                        val count = prefs.getJSONArray(key).length()
                        if (count > 0) TextButton({ save(json("kind" to key, "values" to prefs.getJSONArray(key), "hidden" to false)) }, enabled = !model.busy && !loading) {
                            Text("恢复隐藏的$title · $count 项")
                        }
                    }
                    Text("这些偏好只影响自己的回顾和年册。", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}

@Composable
fun AgeScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit, primaryID: Int? = null) {
    val children = model.profiles.filter { (it.type == "child" || it.raw.text("relationship") == "孩子") &&
        it.birthday.isNotEmpty() && it.raw.optBoolean("growth_enabled") && it.raw.text("status") == "active" }
    var first by rememberSaveable { mutableStateOf(primaryID?.toString().orEmpty()) }
    var second by rememberSaveable { mutableStateOf("") }
    var months by rememberSaveable { mutableStateOf(false) }
    var age by rememberSaveable { mutableIntStateOf(2) }
    val options = children.map { it.id.toString() to it.label }
    val selected = first.ifEmpty { options.firstOrNull()?.first.orEmpty() }
    Column(Modifier.fillMaxSize()) {
        PageBar("按年龄看", close)
        if (options.isEmpty()) {
            EmptyState("请先为孩子填写生日并开启成长记录")
            return@Column
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            FilterChip(months, { age = if (months) age / 12 else (age * 12).coerceAtMost(240); months = !months },
                { Text(if (months) "按月龄" else "按周岁") })
            Spacer(Modifier.weight(1f))
            IconButton({ age-- }, enabled = age > 0) { Icon(Icons.Outlined.Remove, "减小年龄") }
            Text("$age " + if (months) "个月" else "岁")
            IconButton({ age++ }, enabled = age < (if (months) 240 else 120)) { Icon(Icons.Outlined.Add, "增加年龄") }
        }
        Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.weight(1f)) { Choice("孩子", selected, options) { first = it; if (it == second) second = "" } }
            Box(Modifier.weight(1f)) { Choice("同龄对比", second, listOf("" to "不对比") + options.filter { it.first != selected }) { second = it } }
        }
        Text("按拍摄日期计算，不含拍摄时间未知的影像。", Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall)
        Row(Modifier.fillMaxSize().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf(selected, second).filter { it.isNotEmpty() }.forEach { child ->
                val query = listOf("date_basis" to "capture", "order" to "asc", "child_id" to child,
                    "age_months" to (if (months) age else 12 * age).toString(), "age_span" to if (months) "month" else "year")
                key(query) {
                    var rows by remember { mutableStateOf(emptyList<Memory>()) }
                    var cursor by remember { mutableStateOf<String?>(null) }
                    var busy by remember { mutableStateOf(false) }
                    var error by remember { mutableStateOf("") }
                    val task = rememberCoroutineScope()
                    suspend fun load() {
                        busy = true; error = ""
                        try {
                            val params = query + listOfNotNull(cursor?.let { "cursor" to it })
                            val page = TimelinePage.parse(model.api.getObject(YearlyApi.query("/timeline", params), true))
                            rows = rows + page.items
                            cursor = page.next
                        } catch (cancel: CancellationException) { throw cancel }
                        catch (failure: Exception) { error = failure.message ?: "加载失败" }
                        finally { busy = false }
                    }
                    LaunchedEffect(query) { load() }
                    LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(rows, key = { it.id }) { item ->
                            PreviewImage(model.api, item, Modifier.fillMaxWidth().aspectRatio(4f / 3).clickable {
                                navigate(Destination("media", item, collection = rows))
                            })
                            Text(item.previewDateTime.take(10), style = MaterialTheme.typography.bodySmall)
                        }
                        if (busy) item { CircularProgressIndicator() }
                        else if (rows.isEmpty() && error.isEmpty()) item { Text("这个年龄暂无影像") }
                        if (error.isNotEmpty()) item { Text(error) }
                        if (error.isNotEmpty() || cursor != null) item {
                            TextButton({ task.launch { load() } }, enabled = !busy) { Text(if (error.isEmpty()) "加载更多" else "重试") }
                        }
                    }
                }
            }
        }
    }
}
