package family.yearly.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import java.io.ByteArrayOutputStream
import java.time.LocalDateTime
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

@Composable
fun MediaEditor(model: AppModel, memory: Memory, close: () -> Unit, locate: (Memory) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    var detail by remember { mutableStateOf<JSONObject?>(null) }
    LaunchedEffect(memory.id) {
        model.run { detail = model.api.getObject("/media/${memory.id}", true) }
    }
    val row = detail
    if (row == null) {
        PageBar("编辑影像", close)
        return
    }
    var title by remember { mutableStateOf(row.text("title")) }
    var batch by remember { mutableStateOf(row.text("batch_name")) }
    var remark by remember { mutableStateOf(row.text("remark")) }
    var tags by remember { mutableStateOf(row.strings("tags").joinToString("，")) }
    var archive by remember { mutableStateOf(row.text("timeline_date")) }
    var corrected by remember { mutableStateOf(row.text("corrected_taken_at_local")) }
    var offset by remember { mutableStateOf(row.text("corrected_offset_minutes")) }
    var unknown by remember { mutableStateOf(row.optBoolean("time_unknown")) }
    var location by remember { mutableStateOf(row.text("location_name")) }
    var latitude by remember { mutableStateOf(row.text("latitude")) }
    var longitude by remember { mutableStateOf(row.text("longitude")) }
    var share by remember { mutableStateOf(row.optBoolean("link_share_allowed", true)) }
    var adminsOnly by remember { mutableStateOf(!row.optBoolean("share_allowed", true)) }
    var children by remember { mutableStateOf(row.ids("child_ids")) }
    var faceBusy by remember { mutableStateOf(false) }
    FormPage(
        "编辑影像",
        close,
        enabled = account?.canEdit(row) == true && !faceBusy,
        onSave = {
            if (corrected.isNotBlank()) LocalDateTime.parse(corrected)
            val body =
                json(
                    "title" to title,
                    "batch_name" to batch,
                    "remark" to remark,
                    "tags" to
                        tags.split(Regex("[,，]")).map(String::trim).filter(String::isNotBlank),
                    "timeline_date" to archive.ifBlank { null },
                    "corrected_taken_at_local" to corrected.ifBlank { null },
                    "corrected_offset_minutes" to offset.takeIf(String::isNotBlank)?.toInt(),
                    "time_unknown" to unknown,
                    "location_name" to location,
                    "latitude" to latitude.takeIf(String::isNotBlank)?.toDouble(),
                    "longitude" to longitude.takeIf(String::isNotBlank)?.toDouble(),
                    "share_allowed" to !adminsOnly,
                    "link_share_allowed" to share,
                    "child_ids" to children,
                )
            val saved = Memory(model.change("/media/${memory.id}", "PUT", body))
            if (saved.day != memory.day) locate(saved) else close()
        },
    ) {
        Field("标题", title) { title = it }
        Field("批次名称", batch) { batch = it }
        DateField("归档日期", archive) { archive = it }
        Field("备注", remark, multiline = true) { remark = it }
        Field("标签，以逗号分隔", tags) { tags = it }
        SectionTitle("拍摄信息")
        Text(
            "原始拍摄时间 ${row.text("original_taken_at_local", "未知")}",
            style = MaterialTheme.typography.bodySmall,
        )
        Field("修正时间，例如 2026-11-10T12:30:00", corrected) { corrected = it }
        Field("时区偏移分钟，例如 480", offset) { offset = it }
        ToggleRow("拍摄时间未知", unknown) { unknown = it }
        Field("地点", location) { location = it }
        Field("纬度", latitude) { latitude = it }
        Field("经度", longitude) { longitude = it }
        ToggleRow("允许通过外链分享", share) { share = it }
        ToggleRow("仅管理员可见", adminsOnly) { adminsOnly = it }
        if (row.optBoolean("batch_hidden")) {
            Text("所属批次仅管理员可见", style = MaterialTheme.typography.bodySmall)
        } else if (!row.optBoolean("batch_share_allowed", true)) {
            Text("所属批次已关闭链接分享", style = MaterialTheme.typography.bodySmall)
        }
        PeoplePicker(model, children, title = "关联人物与宠物") { children = it }
        if (account?.admin == true) {
            FaceReview(model, memory.id, children, { children = it }, { faceBusy = it })
        }
    }
}

@Composable
private fun FaceReview(model: AppModel, mediaID: Int, linkedIDs: Set<Int>, onLinked: (Set<Int>) -> Unit, onBusy: (Boolean) -> Unit) {
    var expanded by remember(mediaID) { mutableStateOf(false) }
    var state by remember(mediaID) { mutableStateOf<JSONObject?>(null) }
    var choices by remember(mediaID) { mutableStateOf<Map<Int, Int>>(emptyMap()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var clearing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val faces = state?.objects("faces").orEmpty()
    fun storedChoice(face: JSONObject) = if (face.optBoolean("ignored")) -1 else face.optionalInt("child_id") ?: 0
    fun perform(action: String) {
        if (busy) return
        busy = true; onBusy(true); error = ""
        scope.launch {
            try {
                val path = "/faces/media/$mediaID"
                val value = when (action) {
                    "analyze" -> model.api.write("$path/analyze", "POST")
                    "refresh" -> model.api.write("$path/analyze", "POST", json("refresh" to true, "detailed_photo" to true))
                    "confirm" -> model.api.write("$path/confirm", "PUT", json("assignments" to faces.map { face ->
                        val choice = choices[face.getInt("id")] ?: 0
                        json("face_id" to face.getInt("id"), "child_id" to choice.takeIf { it > 0 }, "ignored" to (choice == -1))
                    }))
                    "clear" -> model.api.write(path, "DELETE")
                    else -> model.api.getObject(path, true)
                }
                if (action == "confirm" || action == "clear" || action == "analyze" || action == "refresh") {
                    val old = state?.ids("child_ids").orEmpty()
                    val next = value.ids("child_ids")
                    onLinked((linkedIDs - (old - next)) + (next - old))
                    model.load()
                }
                state = value
                choices = value.objects("faces").associate { it.getInt("id") to storedChoice(it) }
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                error = failure.message ?: "人脸处理失败，请重试。"
            } finally { busy = false; onBusy(false) }
        }
    }
    OutlinedButton({ expanded = !expanded; if (expanded && state == null) perform("load") }, Modifier.fillMaxWidth(), enabled = !busy) {
        Text(if (expanded) "收起人脸匹配" else "人脸匹配 · 确认这里面有谁")
    }
    if (!expanded) return
    Text("选择每张脸对应的人物。确认后会关联档案，并作为后续匹配的参考。", style = MaterialTheme.typography.bodySmall)
    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
    if (error.isNotBlank()) ErrorBanner(error)
    val value = state
    if (value == null) {
        if (!busy) TextButton({ perform("load") }) { Text("重新加载") }
        return
    }
    if (!value.optBoolean("enabled") || !value.optBoolean("ready")) Text(value.text("message"))
    if (!value.optBoolean("analyzed")) {
        Button({ perform("analyze") }, enabled = !busy && value.optBoolean("enabled") && value.optBoolean("ready")) { Text("查找这份影像中的人脸") }
        return
    }
    if (faces.isEmpty()) Text("未检测到清晰人脸，可继续手动关联人物。")
    val changed = faces.any { choices[it.getInt("id")] != storedChoice(it) }
    if (value.optBoolean("refresh_supported")) {
        OutlinedButton({ perform("refresh") }, enabled = !busy && !changed && value.optBoolean("enabled") && value.optBoolean("ready")) { Text("重新查找人脸") }
        Text("保留已确认和忽略的记录，补查遗漏的人脸。请先保存当前选择。", style = MaterialTheme.typography.bodySmall)
    }
    faces.forEachIndexed { number, face ->
        val id = face.getInt("id")
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            coil.compose.AsyncImage(Base64.decode(face.text("thumbnail").substringAfter(','), Base64.DEFAULT), "待确认人脸 ${number + 1}", Modifier.size(60.dp))
            Column(Modifier.weight(1f)) {
                Text("人脸 ${number + 1}")
                if (!face.isNull("frame_seconds")) Text("视频 ${face.optDouble("frame_seconds")} 秒", style = MaterialTheme.typography.bodySmall)
            }
        }
        val current = choices[id] ?: 0
        PeoplePicker(model, setOf(current).filter { it > 0 }.toSet(),
            profiles = model.profiles.filter { it.type != "pet" }, single = true, title = "人物",
            quickLimit = 4, enabled = !busy,
            choices = {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(current == 0, { choices = choices + (id to 0) }, label = { Text("待确认") }, enabled = !busy)
                    FilterChip(current == -1, { choices = choices + (id to -1) }, label = { Text("忽略这张脸") }, enabled = !busy)
                }
            },
        ) { choices = choices + (id to (it.firstOrNull() ?: 0)) }
        if (face.isNull("child_id") && !face.optBoolean("ignored") && face.objects("candidates").isEmpty()) Text("没有足够相似的已确认样本，请手动选择。", style = MaterialTheme.typography.bodySmall)
        face.objects("candidates").forEach { candidate ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                coil.compose.AsyncImage(Base64.decode(candidate.text("reference_thumbnail").substringAfter(','), Base64.DEFAULT), "${candidate.text("name")} 的参考样本", Modifier.size(44.dp))
                Column(Modifier.weight(1f)) {
                    Text("可能是 ${candidate.text("name")}")
                    Text("相似度 ${"%.2f".format(candidate.optDouble("similarity"))}，供人工判断", style = MaterialTheme.typography.bodySmall)
                }
                TextButton({ choices = choices + (id to candidate.getInt("child_id")) }, enabled = !busy) { Text("选择") }
            }
        }
    }
    if (faces.isNotEmpty()) Button({ perform("confirm") }, enabled = !busy && faces.any { choices[it.getInt("id")] != storedChoice(it) }) { Text("确认人物") }
    TextButton({ clearing = true }, enabled = !busy) { Text("清除本影像的人脸样本") }
    if (clearing) ConfirmDialog("清除人脸样本", "清除后将移除这些匹配样本及其新增的人物关联，手动关联保留。", "清除样本", { clearing = false }) { clearing = false; perform("clear") }
}

@Composable
fun EventScreen(
    model: AppModel,
    destination: Destination,
    close: () -> Unit,
    navigate: (Destination) -> Unit,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val existing = destination.item
    var row by
        remember(existing?.id) {
            mutableStateOf<JSONObject?>(if (existing == null) JSONObject() else null)
        }
    LaunchedEffect(existing?.id) {
        if (existing != null)
            model.run { row = model.api.getObject("/events/${existing.id}", true) }
    }
    val value = row ?: return
    if (destination.page == "event") {
        Column(Modifier.fillMaxSize()) {
            PageBar(
                value.text("title", "日记"),
                close,
                actions = {
                    if (account?.canEdit(value) == true)
                        IconButton({
                            navigate(Destination("event-edit", Memory(value.put("kind", "event"))))
                        }) {
                            Icon(Icons.Outlined.Edit, "编辑日记")
                        }
                    IconButton({
                        navigate(
                            Destination(
                                "audit",
                                raw = json("id" to existing?.id),
                                resource = "timeline_event",
                            )
                        )
                    }) {
                        Icon(Icons.Outlined.History, "修改日志")
                    }
                },
            )
            LazyColumn(
                contentPadding = PaddingValues(20.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                item {
                    Text(
                        value.text("start_at").replace('T', ' '),
                        style = MaterialTheme.typography.labelLarge,
                    )
                }
                item { Text(value.text("content"), style = MaterialTheme.typography.bodyLarge) }
                items(value.objects("media").map(::Memory), key = { it.id }) { memory ->
                    TextButton({ navigate(Destination("media", memory)) }) { Text(memory.label) }
                    PreviewImage(
                        model.api,
                        memory,
                        Modifier.fillMaxWidth().height(240.dp),
                        "preview",
                    )
                }
            }
        }
        return
    }
    val scope = model.api.scope
    val draftKey = scope + "|" + destination.day + "|" + destination.ids.sorted().joinToString(",")
    key(draftKey, existing?.id) {
        DiaryForm(model, destination, value, scope, draftKey, account?.admin == true, close)
    }
}

@Composable
private fun DiaryForm(
    model: AppModel, destination: Destination, value: JSONObject, scope: String, draftKey: String,
    admin: Boolean, close: () -> Unit,
) {
    val existing = destination.item
    val drafts = remember { model.getApplication<YearlyApplication>().getSharedPreferences("diary-drafts", 0) }
    val saved = remember { if (existing == null) drafts.getString(draftKey, null) else null }

    var form by remember { mutableStateOf<DiaryEntry?>(null) }
    var warning by remember { mutableStateOf("") }
    var attempt by remember { mutableIntStateOf(0) }
    var loadError by remember { mutableStateOf("") }
    LaunchedEffect(attempt) {
        loadError = ""
        try {
            val initial = DiaryEntry.from(saved?.let(::JSONObject) ?: value, destination, saved != null)
            if (saved == null) {
                form = initial
            } else {
                val visible = mutableSetOf<Int>()
                for (chunk in initial.mediaIds.chunked(200)) {
                    if (model.api.scope != scope) return@LaunchedEffect
                    val page = model.api.write("/family/selection", "POST", json("ids" to chunk), invalidateLists = false)
                    visible += page.objects("items").map { it.getInt("id") }
                }
                if (model.api.scope != scope) return@LaunchedEffect
                val restored = initial.restrictTo(visible, model.profiles.map { it.id }.toSet())
                if (restored != initial) warning = "部分影像或档案已不可用，已从本次编辑中移除。保存前请核对。"
                form = restored
            }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { loadError = failure.message ?: "草稿加载失败" }
    }
    val entry = form
    if (entry == null) {
        Column {
            PageBar(if (existing == null) "写日记" else "编辑日记", close)
            if (loadError.isEmpty()) LinearProgressIndicator(Modifier.fillMaxWidth())
            else {
                ErrorBanner(loadError)
                TextButton({ attempt++ }) { Text("重试") }
            }
        }
        return
    }
    var submitting by remember { mutableStateOf(false) }
    var chooser by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    FormPage(
        if (existing == null) "写日记" else "编辑日记",
        close,
        enabled = entry.title.isNotBlank() && entry.share != null && entry.titleLength <= 255,
        onSave = {
            check(model.api.scope == scope && entry.share != null)
            if (entry.start.isNotBlank()) LocalDateTime.parse(entry.start)
            if (entry.end.isNotBlank()) LocalDateTime.parse(entry.end)
            submitting = true
            try {
                model.change(
                    existing?.let { "/events/${it.id}" } ?: "/events",
                    if (existing == null) "POST" else "PUT",
                    entry.payload(),
                )
                if (existing == null) drafts.edit().remove(draftKey).apply()
                if (model.api.scope == scope) close()
            } finally { submitting = false }
        },
    ) {
        if (existing == null) TextButton({
            if (model.api.scope != scope) return@TextButton
            drafts.edit().putString(draftKey, entry.payload().toString()).apply()
            close()
        }, enabled = !submitting && (entry.title.isNotEmpty() || entry.content.isNotEmpty())) { Text("保存到本机草稿") }
        if (warning.isNotEmpty()) Text(warning, color = MaterialTheme.colorScheme.error)
        Field(if (entry.prefix.isEmpty()) "日记标题" else "精选名称", entry.title) { form = entry.copy(title = it) }
        if (entry.titleLength > 255) Text("标题太长，请缩短后再保存。", color = MaterialTheme.colorScheme.error)
        Field("写下这一天的回忆", entry.content, multiline = true) { form = entry.copy(content = it) }
        Field("开始时间，例如 2026-11-10T12:00:00", entry.start) { form = entry.copy(start = it) }
        Field("结束时间，可留空", entry.end) { form = entry.copy(end = it) }
        if (entry.share == null) {
            Text("草稿未记录可见范围，请在保存前选择。")
            OutlinedButton({ form = entry.copy(share = false) }) { Text("仅管理员可见") }
            OutlinedButton({ form = entry.copy(share = true) }) { Text("家人可见并可通过外链分享") }
        } else ToggleRow("家人可见并可通过外链分享", entry.share) { form = entry.copy(share = it) }
        if (!admin && entry.share != true) {
            Text("仅管理员可见。正式保存后你也无法查看。", color = MaterialTheme.colorScheme.error)
        } else Text("关闭后，此日记仅管理员可见，也不会出现在任何分享链接中。", style = MaterialTheme.typography.bodySmall)
        SectionTitle("人物与宠物")
        PeoplePicker(model, entry.children) { form = entry.copy(children = it) }
        OutlinedButton({ chooser = true }) { Text("选择关联影像 · ${entry.mediaIds.size} 项") }
        Choice(
            "封面影像",
            entry.cover?.toString().orEmpty(),
            listOf("" to "不设置封面") + entry.mediaIds.map { it.toString() to "影像 #$it" },
        ) {
            form = entry.copy(cover = it.toIntOrNull())
        }
        if (existing != null)
            TextButton({ deleting = true }) {
                Text("将日记移入回收站", color = MaterialTheme.colorScheme.error)
            }
    }
    if (chooser)
        MediaChooser(model, entry.mediaIds, false, { chooser = false }) { ids ->
            form = entry.copy(mediaIds = ids, cover = entry.cover?.takeIf { it in ids })
            chooser = false
        }
    if (deleting)
        ConfirmDialog("移入回收站", "日记可以从回收站恢复。", "移入回收站", { deleting = false }) {
            deleting = false
            model.run {
                model.change("/events/${existing!!.id}", "DELETE")
                close()
            }
        }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MediaChooser(
    model: AppModel,
    initial: Set<Int>,
    photosOnly: Boolean,
    close: () -> Unit,
    selected: (Set<Int>) -> Unit,
) {
    var ids by remember { mutableStateOf(initial) }
    var page by remember { mutableIntStateOf(1) }
    var rows by remember { mutableStateOf<List<Memory>>(emptyList()) }
    var total by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    LaunchedEffect(page) {
        loading = true
        try {
            val result =
                model.api.getObject(
                    "/media?page=$page&page_size=30" + if (photosOnly) "&media_type=photo" else ""
                )
            rows = (rows + result.objects("items").map(::Memory)).distinctBy { it.id }
            total = result.getInt("total")
        } catch (failure: Exception) {
            error = failure.message.orEmpty()
        } finally {
            loading = false
        }
    }
    MotionBottomSheet(onDismissRequest = close) { dismissSheet ->
        Column(Modifier.fillMaxHeight(.9f).padding(horizontal = 20.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("选择影像", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                TextButton({ dismissSheet { selected(ids) } }) { Text("完成（${ids.size}）") }
            }
            if (error.isNotBlank()) ErrorBanner(error)
            LazyColumn(Modifier.weight(1f)) {
                items(rows, key = { it.id }) { memory ->
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        PreviewImage(model.api, memory, Modifier.size(64.dp))
                        Column(Modifier.weight(1f).padding(12.dp)) {
                            Text(memory.label)
                            Text(memory.day, style = MaterialTheme.typography.labelSmall)
                        }
                        Checkbox(
                            memory.id in ids,
                            { checked ->
                                ids =
                                    if (photosOnly) setOf(memory.id)
                                    else if (checked) ids + memory.id else ids - memory.id
                            },
                        )
                    }
                }
                if (rows.size < total)
                    item { TextButton({ page++ }, enabled = !loading) { Text("加载更多影像") } }
                if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProfileEditor(
    model: AppModel,
    existing: JSONObject?,
    close: () -> Unit,
    navigate: (Destination) -> Unit,
) {
    val context = LocalContext.current
    val row = existing ?: JSONObject()
    var name by remember { mutableStateOf(row.text("name")) }
    var nickname by remember { mutableStateOf(row.text("nickname")) }
    var type by remember { mutableStateOf(row.text("profile_type", "child")) }
    var birthday by remember { mutableStateOf(row.text("birthday")) }
    var birthTime by remember { mutableStateOf(row.text("birth_time")) }
    var gender by remember { mutableStateOf(row.text("gender")) }
    var relationship by remember { mutableStateOf(row.text("relationship")) }
    var species by remember { mutableStateOf(row.text("species")) }
    var breed by remember { mutableStateOf(row.text("breed")) }
    var description by remember { mutableStateOf(row.text("description")) }
    var color by remember { mutableStateOf(row.text("theme_color", "#bf775d")) }
    var sort by remember { mutableStateOf(row.text("sort_order", "0")) }
    var status by remember { mutableStateOf(row.text("status", "active")) }
    var growth by remember { mutableStateOf(row.optBoolean("growth_enabled", true)) }
    var avatar by remember { mutableStateOf(row.optionalInt("avatar_media_id")) }
    var avatarBytes by remember { mutableStateOf<ByteArray?>(null) }
    var chooser by remember { mutableStateOf(false) }
    val picker =
        rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
            if (uri != null)
                model.run {
                    avatarBytes = prepareAvatar(context, uri)
                }
        }
    FormPage(
        if (existing == null) "添加家人或宠物" else "编辑家人资料",
        close,
        enabled = name.isNotBlank(),
        onSave = {
            var avatarId = avatar
            if (avatarBytes != null) avatarId = uploadAvatar(model.api, avatarBytes!!)
            val body =
                json(
                    "name" to name,
                    "nickname" to nickname,
                    "profile_type" to type,
                    "birthday" to birthday.ifBlank { null },
                    "birth_time" to birthTime.ifBlank { null },
                    "gender" to gender.ifBlank { null },
                    "relationship" to relationship,
                    "species" to species,
                    "breed" to breed,
                    "description" to description,
                    "theme_color" to color,
                    "sort_order" to sort.toInt(),
                    "status" to status,
                    "growth_enabled" to growth,
                    "avatar_media_id" to avatarId,
                )
            model.change(
                existing?.let { "/children/${it.getInt("id")}" } ?: "/children",
                if (existing == null) "POST" else "PUT",
                body,
            )
            model.profiles = model.api.getArray("/children", true).map(::Profile)
            close()
        },
    ) {
        if (avatarBytes != null)
            coil.compose.AsyncImage(avatarBytes, "新头像预览", Modifier.size(100.dp))
        Text(if (avatarBytes != null) "已选择新头像，保存资料时上传" else avatar?.let { "当前头像 #$it" } ?: "使用默认头像")
        FlowRow {
            TextButton({ picker.launch("image/*") }) { Text("从设备选择头像") }
            TextButton({ chooser = true }) { Text("从影像库选择") }
            TextButton({
                avatar = null
                avatarBytes = null
            }) {
                Text("清除")
            }
        }
        Field("姓名", name) { name = it }
        Field("昵称", nickname) { nickname = it }
        Choice("档案类型", type, listOf("child" to "孩子", "person" to "家人", "pet" to "宠物")) { type = it }
        DateField("出生日期", birthday) { birthday = it }
        Field("出生时间，例如 08:30:00", birthTime) { birthTime = it }
        Field("性别", gender) { gender = it }
        Field("关系", relationship) { relationship = it }
        if (type == "pet") {
            Field("物种", species) { species = it }
            Field("品种", breed) { breed = it }
        }
        ToggleRow("显示成长年龄", growth) { growth = it }
        Field("介绍", description, multiline = true) { description = it }
        Field("主题颜色，例如 #bf775d", color) { color = it }
        Field("排序", sort) { sort = it }
        Choice("档案状态", status, listOf("active" to "正常", "archived" to "已归档")) { status = it }
        if (existing != null)
            TextButton({
                navigate(
                    Destination(
                        "audit",
                        raw = json("id" to existing.getInt("id")),
                        resource = "child",
                    )
                )
            }) {
                Text("查看修改记录")
            }
    }
    if (chooser)
        MediaChooser(model, avatar?.let(::setOf).orEmpty(), true, { chooser = false }) {
            avatar = it.firstOrNull()
            avatarBytes = null
            chooser = false
        }
}

@Composable
fun OwnFamilyAvatarEditor(model: AppModel, profile: Profile, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val account by model.api.account.collectAsStateWithLifecycle()
    var portrait by remember { mutableStateOf<ByteArray?>(null) }
    var uploadKey by remember { mutableStateOf(UUID.randomUUID()) }
    var removed by remember { mutableStateOf(false) }
    var preparing by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var photoError by remember { mutableStateOf("") }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) {
            preparing = true
            photoError = ""
            scope.launch {
                try {
                    portrait = prepareAvatar(context, uri)
                    uploadKey = UUID.randomUUID()
                    removed = false
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    photoError = "无法读取这张照片，请换一张。"
                } finally {
                    preparing = false
                }
            }
        }
    }
    val changed = portrait != null || removed
    FormPage(
        "更换家人头像", close,
        enabled = changed && !preparing && account?.familyProfileId == profile.id,
        onSave = {
            val accountScope = model.api.scope
            photoError = ""
            saving = true
            try {
                val avatarId = portrait?.let { uploadAvatar(model.api, it, uploadKey) }
                check(model.api.scope == accountScope) { "登录状态已变化，请重新打开档案。" }
                val updated = Profile(model.api.write("/children/${profile.id}/avatar", body = json("avatar_media_id" to avatarId)))
                if (model.api.scope == accountScope) {
                    model.profiles = model.profiles.map { if (it.id == updated.id) updated else it }
                }
                close()
            } finally {
                saving = false
            }
        },
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            val shape = MaterialTheme.shapes.medium
            val draft = portrait
            if (draft != null) {
                coil.compose.AsyncImage(draft, "新头像预览", Modifier.size(72.dp).clip(shape), contentScale = ContentScale.Crop)
            } else {
                FamilyPortrait(model, profile, Modifier.size(72.dp), shape, avatarId = profile.avatar.takeUnless { removed })
            }
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(profile.label, style = MaterialTheme.typography.titleMedium)
                Text(if (changed) "头像改动待保存" else "头像预览", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        TextButton({ picker.launch("image/*") }, enabled = !preparing && !saving) { Text("从手机相册选头像") }
        if (portrait != null || (profile.avatar != null && !removed)) {
            TextButton({
                portrait = null
                removed = profile.avatar != null
                photoError = ""
            }, enabled = !preparing && !saving) { Text("移除头像") }
        }
        if (preparing) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (photoError.isNotEmpty()) ErrorBanner(photoError)
    }
}

private suspend fun prepareAvatar(context: Context, uri: Uri): ByteArray = withContext(Dispatchers.IO) {
    val bitmap = if (Build.VERSION.SDK_INT >= 28) {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
            val ratio = maxOf(info.size.width, info.size.height) / 1024f
            if (ratio > 1) {
                decoder.setTargetSize(
                    (info.size.width / ratio).toInt().coerceAtLeast(1),
                    (info.size.height / ratio).toInt().coerceAtLeast(1),
                )
            }
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }
    } else {
        context.contentResolver.openInputStream(uri)?.use(BitmapFactory::decodeStream)
    } ?: error("无法读取这张照片，请换一张。")
    val size = minOf(bitmap.width, bitmap.height)
    val cropped = Bitmap.createBitmap(bitmap, (bitmap.width - size) / 2, (bitmap.height - size) / 2, size, size)
    val scaled = Bitmap.createScaledBitmap(cropped, 512, 512, true)
    ByteArrayOutputStream().use { output ->
        check(scaled.compress(Bitmap.CompressFormat.JPEG, 90, output)) { "无法生成头像。" }
        output.toByteArray()
    }
}

private suspend fun uploadAvatar(api: YearlyApi, bytes: ByteArray, key: UUID = UUID.randomUUID()): Int =
    withContext(Dispatchers.IO) {
        val fingerprint = bytes.inputStream().use { FileIntegrity.fingerprint(it) }
        val file =
            json(
                "original_filename" to "avatar.jpg",
                "mime_type" to "image/jpeg",
                "file_role" to "original",
                "file_size" to fingerprint.size,
                "sha256" to fingerprint.sha256,
                "crc64" to fingerprint.crc64,
            )
        val created =
            api.write(
                "/uploads",
                "POST",
                json(
                    "purpose" to "avatar",
                    "media_type" to "photo",
                    "files" to JSONArray(listOf(file)),
                ),
                key.toString(),
            )
        for (task in created.objects("tasks")) {
            val id = task.getString("id")
            val status = api.getObject("/uploads/$id", true)
            if (status.text("status") == "complete") continue
            if (!status.optBoolean("uploaded")) {
                val signed = api.write("/uploads/$id/sign?number=1", "POST")
                val url = signed.getString("url").toHttpUrl()
                check(url.isHttps) { "头像上传地址必须使用 HTTPS" }
                val request = okhttp3.Request.Builder().url(url).put(bytes.toRequestBody())
                val headers = signed.getJSONObject("headers")
                for (header in headers.keys()) request.header(header, headers.getString(header))
                api.client.newCall(request.build()).execute().use {
                    check(it.isSuccessful) { "头像上传失败" }
                }
            }
            check(api.write("/uploads/$id/complete", "POST").text("status") == "complete") {
                "服务端尚未确认头像完整性"
            }
        }
        created.getInt("media_id")
    }
