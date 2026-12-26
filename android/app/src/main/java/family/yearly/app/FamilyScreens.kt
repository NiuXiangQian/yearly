package family.yearly.app

import android.Manifest
import android.os.Build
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
import org.json.JSONArray
import org.json.JSONObject

@Composable
private fun FamilyAlertToggle(model: AppModel) {
    val context = LocalContext.current
    val scope = model.api.scope
    var enabled by remember(scope) { mutableStateOf(FamilyAlerts.enabled(context, scope)) }
    var denied by remember { mutableStateOf(false) }
    fun change(granted: Boolean) {
        if (scope != model.api.scope) return
        enabled = granted
        FamilyAlerts.configure(context, scope, enabled)
    }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        change(granted)
        denied = !granted
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("系统通知", Modifier.weight(1f))
        Switch(enabled, { value ->
            if (value && Build.VERSION.SDK_INT >= 33) launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
            else change(value)
        })
    }
    Text(if (denied) "请在系统设置中允许通知。" else "后台检查由系统调度，提醒可能延迟。",
        style = MaterialTheme.typography.bodySmall)
}

@Composable
fun FamilyList(model: AppModel, destination: Destination, close: (() -> Unit)?, navigate: (Destination) -> Unit) {
    val inbox = destination.page == "inbox"
    val selection = destination.page == "selection"
    val title = when { inbox -> "家人新上传"; selection -> "本次上传"; else -> "我的收藏" }
    val scope = model.api.scope
    var unreadOnly by rememberSaveable { mutableStateOf(false) }
    var loadedThrough by remember { mutableIntStateOf(0) }
    var confirmRead by remember { mutableStateOf<List<Int>>(emptyList()) }
    var rows by remember { mutableStateOf(emptyList<Memory>()) }
    var cursor by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var attempt by remember { mutableIntStateOf(0) }
    val task = rememberCoroutineScope()

    suspend fun load(more: Boolean = false) {
        if (busy) return
        busy = true
        error = ""
        try {
            val next = if (more) cursor else null
            val response = when {
                inbox -> model.api.getObject("/family/updates?unread_only=$unreadOnly" + (next?.let { "&before=$it" } ?: ""), true)
                selection -> {
                    val start = next?.toInt() ?: 0
                    val chunk = destination.ids.drop(start).take(100)
                    model.api.write("/family/selection", "POST", json("ids" to chunk), invalidateLists = false)
                        .apply { if (start + chunk.size < destination.ids.size) put("next_cursor", start + chunk.size) }
                }
                else -> model.api.getObject(YearlyApi.query("/timeline", buildList {
                    add("favorites_only" to "true")
                    if (next != null) add("cursor" to next)
                }), true)
            }
            if (scope != model.api.scope) return
            if (inbox) {
                if (!more) loadedThrough = response.getInt("latest_id")
                model.receivedSummary(scope, response)
            }
            val page = response.objects("items").map(::Memory)
            rows = ((if (more) rows else emptyList()) + page).distinctBy { it.id }
            cursor = response.text("next_cursor").ifEmpty { null }
        } catch (cancel: CancellationException) { throw cancel }
        catch (failure: Exception) { error = failure.message ?: "加载失败" }
        finally { busy = false }
    }
    if (confirmRead.isNotEmpty()) {
        AlertDialog(onDismissRequest = { confirmRead = emptyList() },
            title = { Text("标记当前列表中的 ${confirmRead.size} 项未读通知？") },
            confirmButton = {
                TextButton({
                    val ids = confirmRead
                    confirmRead = emptyList()
                    model.markNoticesRead(ids) {
                        rows = rows.map { if (it.raw.optionalInt("notice_id") in ids)
                            Memory(JSONObject(it.raw.toString()).put("unread", false)) else it }
                            .filter { !unreadOnly || it.raw.optBoolean("unread") }
                    }
                }) { Text("标为已读") }
            },
            dismissButton = { TextButton({ confirmRead = emptyList() }) { Text("取消") } })
    }
    LaunchedEffect(unreadOnly, attempt) { rows = emptyList(); cursor = null; load() }
    Column(Modifier.fillMaxSize()) {
        PageBar(title, close, actions = {
            IconButton({ attempt++ }, enabled = !busy) { Icon(Icons.Outlined.Refresh, "刷新") }
        })
        LazyColumn(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (inbox) item {
                FamilyAlertToggle(model)
                if (!busy && model.latestNotice > loadedThrough) TextButton({ attempt++ }) { Text("有新上传，点按刷新") }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FilterChip(unreadOnly, { unreadOnly = !unreadOnly }, { Text("只看未读 · ${model.unread}") }, enabled = !busy)
                    Spacer(Modifier.weight(1f))
                    val unread = rows.filter { it.raw.optBoolean("unread") }
                    TextButton({ confirmRead = unread.mapNotNull { it.raw.optionalInt("notice_id") } }, enabled = !busy && unread.isNotEmpty() && !model.busy) {
                        Text("标记已读 · ${unread.size} 项")
                    }
                }
            }
            if (rows.isEmpty() && !busy && error.isBlank()) item { EmptyState("暂无内容", title) }
            items(rows, key = { it.id }) { row ->
                Row(Modifier.fillMaxWidth().clickable {
                    navigate(Destination("media", item = row, collection = rows))
                }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    PreviewImage(model.api, row, Modifier.size(105.dp, 82.dp))
                    Column(Modifier.weight(1f)) {
                        Text(if (inbox) "${row.uploader} 上传了${typeLabel(row.type)}" else row.label,
                            style = MaterialTheme.typography.titleSmall)
                        if (inbox) row.uploadedAt?.let {
                            Text(it.format(DateTimeFormatter.ofPattern("MM-dd HH:mm")), style = MaterialTheme.typography.bodySmall)
                        }
                        Text("归档 · ${row.day}", style = MaterialTheme.typography.bodySmall)
                    }
                    if (inbox && row.raw.optBoolean("unread")) Badge { Text("新") }
                }
            }
            if (busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            if (error.isNotEmpty()) item { Text(error, color = MaterialTheme.colorScheme.error) }
            if (cursor != null || error.isNotEmpty()) item {
                TextButton({ task.launch { load(cursor != null) } }, enabled = !busy) { Text(if (error.isEmpty()) "加载更多" else "重试") }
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
    fun save(change: (JSONObject) -> Unit) {
        if (settings == null || model.busy || loading) return
        model.run {
            val prefs = model.api.getObject("/family/preferences", true)
            if (scope == model.api.scope) {
                change(prefs)
                model.api.write("/family/preferences", "PUT", prefs, invalidateLists = false)
                replacing = ""
                attempt++
            }
        }
    }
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
                        Button({ save { it.getJSONObject("covers").put(replacing, row.id) } }, enabled = !loading && !model.busy) {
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
                                DropdownMenuItem({ Text("不再回顾这张") }, { menu = false; save { it.getJSONArray("hidden_media").put(row.id) } })
                                DropdownMenuItem({ Text("不再回顾这一天") }, { menu = false; save { it.getJSONArray("hidden_days").put(row.day) } })
                                row.children.forEach { profile ->
                                    DropdownMenuItem({ Text("不再回顾含${profile.label}的影像") },
                                        { menu = false; save { it.getJSONArray("hidden_profiles").put(profile.id) } })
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
                        Switch(prefs.getBoolean("enabled"), { value -> save { it.put("enabled", value) } }, enabled = !loading && !model.busy)
                    }
                    listOf("hidden_media" to "影像", "hidden_days" to "日期", "hidden_profiles" to "家人").forEach { (key, title) ->
                        val count = prefs.getJSONArray(key).length()
                        if (count > 0) TextButton({ save { it.put(key, JSONArray()) } }, enabled = !model.busy && !loading) {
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
