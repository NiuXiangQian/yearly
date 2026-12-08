package family.yearly.app

import android.util.Base64
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

@Composable
fun PhotoAssistantScreen(
    model: AppModel,
    navigate: (Destination) -> Unit,
    close: (() -> Unit)? = null,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    Column(Modifier.fillMaxSize()) {
        if (close != null) PageBar("照片助手", close)
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            if (account?.admin == true)
                SettingsGroup("") {
                    SettingsAction("整理到家人相册", "选择影像，再关联家人或宠物", Icons.Outlined.Collections) {
                        navigate(Destination("album-curation"))
                    }
                    HorizontalDivider()
                    SettingsAction("疑似重复", "对比系统发现的相似照片和视频", Icons.Outlined.Compare) {
                        navigate(Destination("duplicate-review"))
                    }
                }
            if (account?.admin == true) {
                SettingsGroup("人物与宠物") {
                    SettingsAction("确认人物与宠物", "查看待确认的人脸和宠物", Icons.Outlined.Face) {
                        navigate(Destination("face-review"))
                    }
                }
                SettingsGroup("记录与设置") {
                    SettingsAction("自动整理记录", "", Icons.Outlined.History) {
                        navigate(Destination("organization-review"))
                    }
                    HorizontalDivider()
                    SettingsAction("自动整理设置", "", Icons.Outlined.Tune) {
                        navigate(Destination("organization-settings"))
                    }
                }
            }
        }
    }
}

@Composable
fun PhotoReviewScreen(
    model: AppModel,
    destination: Destination,
    close: () -> Unit,
    navigate: (Destination) -> Unit,
) {
    val faces = destination.page == "face-review"
    var kind by remember { mutableStateOf(if (faces) "face" else "") }
    var reviewScope by remember { mutableStateOf("pending") }
    var cursor by remember(kind, reviewScope) { mutableStateOf<Int?>(null) }
    var next by remember(kind, reviewScope) { mutableStateOf<Int?>(null) }
    var items by remember(kind, reviewScope) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var count by remember(kind, reviewScope) { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf("") }
    var refresh by remember { mutableIntStateOf(0) }
    val faceQueue = faces && kind == "face"
    LaunchedEffect(kind, reviewScope, cursor, refresh, model.revision) {
        loading = true
        error = ""
        try {
            val parameters = buildList {
                add("scope" to reviewScope)
                if (!faceQueue && kind.isNotBlank()) add("kind" to kind)
                cursor?.let { add("before" to it.toString()) }
            }
            val result =
                model.api.getObject(
                    YearlyApi.query(
                        if (faceQueue) "/faces/review" else "/organization/reviews",
                        parameters,
                    ),
                    true,
                )
            items =
                if (cursor == null) result.objects("items")
                else (items + result.objects("items")).distinctBy { it.getInt("id") }
            next = result.optionalInt("next_cursor")
            count = result.optInt(if (faceQueue) "pending_faces" else "pending")
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "读取审核记录失败"
        } finally {
            loading = false
        }
    }
    Column(Modifier.fillMaxSize()) {
        PageBar(
            if (faces) "确认人物与宠物" else "自动整理记录",
            close,
            actions = {
                IconButton({
                    cursor = null
                    refresh++
                }) {
                    Icon(Icons.Outlined.Refresh, "刷新审核记录")
                }
            },
        )
        LazyColumn(
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item {
                if (faces) Choice("审核对象", kind, listOf("face" to "人物", "pet" to "宠物")) { kind = it }
                else
                    Choice("记录范围", reviewScope, listOf("pending" to "待确认", "all" to "全部记录")) {
                        reviewScope = it
                    }
                Text(
                    "待确认 $count 项",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            items(items, key = { it.getInt("id") }) { row ->
                val memory = Memory(row.getJSONObject("media"))
                val id = row.getInt("id")
                val proposal = row.optJSONObject("proposed")
                var person by
                    remember(faceQueue, id) {
                        mutableStateOf(
                            if (faceQueue) ""
                            else proposal?.optionalInt("child_id")?.toString().orEmpty()
                        )
                    }
                val thumbnail = row.text("thumbnail")
                val pending = faceQueue || row.text("status") == "pending"
                val tags = proposal?.strings("tags").orEmpty()
                val reviewProfiles =
                    model.profiles.filter { profile ->
                        profile.raw.text("status") == "active" &&
                            if (kind == "pet" || row.text("kind") == "pet") profile.type == "pet"
                            else profile.type != "pet"
                    }
                fun applyReview(accept: Boolean) {
                    model.run {
                        if (faceQueue) {
                            val assignment =
                                json(
                                    "face_id" to id,
                                    "child_id" to if (accept) person.toInt() else null,
                                    "ignored" to !accept,
                                )
                            model.api.write(
                                "/faces/media/${memory.id}/confirm",
                                "PUT",
                                json("assignments" to listOf(assignment)),
                            )
                        } else {
                            val selected = person.toIntOrNull()
                            val action =
                                if (!accept) "reject"
                                else if (
                                    tags.isNotEmpty() ||
                                        selected == proposal?.optionalInt("child_id")
                                )
                                    "approve"
                                else "correct"
                            val body = json("action" to action)
                            if (action == "correct") body.put("child_id", selected)
                            model.api.write("/organization/reviews/$id", "PUT", body)
                        }
                        model.load()
                        cursor = null
                        refresh++
                    }
                }
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(
                        Modifier.fillMaxWidth().padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        MediaListRow(model.api, memory) {
                            navigate(Destination("media", memory, collection = listOf(memory)))
                        }
                        if (thumbnail.isNotBlank()) {
                            val art =
                                remember(thumbnail) {
                                    Base64.decode(thumbnail.substringAfter(','), Base64.DEFAULT)
                                }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                AsyncImage(
                                    art,
                                    if (faces && kind == "face") "待确认人脸" else "待确认影像区域",
                                    Modifier.size(64.dp).clip(MaterialTheme.shapes.small),
                                    contentScale = ContentScale.Crop,
                                )
                                if (faceQueue) {
                                    val candidates =
                                        row.objects("candidates")
                                            .map { it.text("name") }
                                            .filter(String::isNotBlank)
                                    if (candidates.isNotEmpty())
                                        Text(
                                            "候选 · ${candidates.joinToString("、")}",
                                            style = MaterialTheme.typography.bodySmall,
                                        )
                                }
                            }
                        }
                        if (tags.isNotEmpty()) Text("建议标签 · ${tags.joinToString("、")}")
                        if (pending) {
                            if (tags.isEmpty())
                                PeoplePicker(model, setOfNotNull(person.toIntOrNull()), profiles = reviewProfiles,
                                    title = "关联档案", single = true, quickLimit = 4, enabled = !model.busy,
                                ) { person = it.firstOrNull()?.toString().orEmpty() }
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                FilledTonalButton(
                                    { applyReview(true) },
                                    enabled =
                                        !model.busy && (tags.isNotEmpty() || person.isNotEmpty()),
                                ) {
                                    Text("确认")
                                }
                                TextButton({ applyReview(false) }, enabled = !model.busy) {
                                    Text(if (faceQueue) "忽略" else "不采用")
                                }
                            }
                        } else
                            Text(
                                when (row.text("status")) {
                                    "approved" -> "已确认"
                                    "corrected" -> "已修正"
                                    "rejected" -> "未采用"
                                    else -> "已处理"
                                },
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodySmall,
                            )
                    }
                }
            }
            item {
                when {
                    loading -> LinearProgressIndicator(Modifier.fillMaxWidth())
                    error.isNotEmpty() -> {
                        Text(error, color = MaterialTheme.colorScheme.error)
                        TextButton({ refresh++ }) { Text("重试") }
                    }
                    items.isEmpty() -> EmptyState("暂无需要处理的记录")
                    next != null -> TextButton({ cursor = next }) { Text("加载更多记录") }
                }
            }
        }
    }
}

@Composable
fun PhotoOrganizationSettings(model: AppModel, close: () -> Unit) {
    var options by remember { mutableStateOf<JSONObject?>(null) }
    var tags by remember { mutableStateOf(false) }
    var people by remember { mutableStateOf(false) }
    var excluded by remember { mutableStateOf(emptySet<Int>()) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(retry) {
        model.run {
            val current = model.api.getObject("/organization/settings", true)
            tags = current.getBoolean("tags_enabled")
            people = current.getBoolean("people_enabled")
            excluded = current.ids("face_excluded_child_ids")
            options = current
        }
    }
    val initial = options
    if (initial == null) {
        Column {
            PageBar("自动整理设置", close)
            if (model.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            else TextButton({ retry++ }) { Text("重新读取设置") }
        }
    } else
        FormPage(
            "自动整理设置",
            close,
            onSave = {
                val body =
                    JSONObject(initial.toString())
                        .put("tags_enabled", tags)
                        .put("people_enabled", people)
                        .put("face_excluded_child_ids", org.json.JSONArray(excluded.toList()))
                model.api.write("/organization/settings", "PUT", body)
                close()
            },
        ) {
            ToggleRow("自动整理标签", tags) { tags = it }
            ToggleRow("自动整理人物与宠物", people) { people = it }
            Text("排除人脸自动匹配", style = MaterialTheme.typography.titleMedium)
            PeoplePicker(
                model,
                excluded,
                profiles = model.profiles.filter { it.type != "pet" && it.raw.text("status") == "active" },
            ) {
                excluded = it
            }
        }
}
