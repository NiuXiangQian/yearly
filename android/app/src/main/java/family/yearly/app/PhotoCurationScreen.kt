package family.yearly.app

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

private data class DuplicateCopy(val media: Memory, val shares: Int)

private data class DuplicatePair(val raw: JSONObject) {
    val id = raw.getInt("id")
    val status = raw.getString("status")
    val preferred = raw.getInt("recommended_id")
    val copies = raw.objects("copies").map { DuplicateCopy(Memory(it.getJSONObject("media")), it.getInt("active_share_count")) }
    val title = when (raw.getString("kind")) {
        "video" -> "视频内容相近"
        "live_photo" -> "实况照片内容相近"
        "still" -> "静帧相近，实况内容有差异"
        else -> "照片画面相近"
    }
}

@Composable
fun DuplicateReviewScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    var scope by remember { mutableStateOf("pending") }
    var reading by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    var cursor by remember(scope, revision) { mutableStateOf<Int?>(null) }
    var page by remember(scope, revision) { mutableStateOf<JSONObject?>(null) }
    var pairs by remember(scope, revision) { mutableStateOf<List<DuplicatePair>>(emptyList()) }
    var error by remember { mutableStateOf("") }
    var notice by remember { mutableStateOf("") }
    var comparison by remember { mutableStateOf<DuplicatePair?>(null) }
    var keep by remember { mutableStateOf<Pair<DuplicatePair, DuplicateCopy>?>(null) }

    LaunchedEffect(scope, revision, cursor) {
        reading = true
        error = ""
        try {
            val query = listOfNotNull("scope" to scope, cursor?.let { "before" to it.toString() })
            val response = model.api.getObject(YearlyApi.query("/curation/duplicates", query), true)
            pairs = (pairs + response.objects("items").map(::DuplicatePair)).distinctBy { it.id }
            page = response
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "读取检测结果失败"
        } finally {
            reading = false
        }
    }

    fun review(pair: DuplicatePair, status: String) {
        model.run {
            model.api.write("/curation/duplicates/${pair.id}", "POST", json("status" to status))
            comparison = null
            notice = when (status) {
                "duplicate" -> "已确认重复，两份影像均已保留。"
                "different" -> "已标为不同影像。"
                else -> "已忽略这组，两份影像均已保留。"
            }
            revision++
        }
    }

    Column(Modifier.fillMaxSize()) {
        PageBar("疑似重复", close, actions = {
            IconButton({ revision++ }, enabled = !reading && !model.busy) { Icon(Icons.Outlined.Refresh, "刷新检测结果") }
        })
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Choice("范围", scope, listOf("pending" to "待确认", "reviewed" to "已处理"), enabled = !reading && !model.busy) {
                    scope = it
                    notice = ""
                }
                page?.let {
                    Text("已检测 ${it.getInt("scanned")} / ${it.getInt("total")} 项影像", style = MaterialTheme.typography.bodySmall)
                    if (it.getInt("failed") > 0) Text("${it.getInt("failed")} 项检测失败，后台会重试。")
                }
                if (notice.isNotEmpty()) Text(notice, color = MaterialTheme.colorScheme.primary)
            }
            items(pairs, key = { it.id }) { pair ->
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton({ comparison = pair }) { Text(pair.title + " · 查看对比") }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            pair.copies.forEachIndexed { index, copy ->
                                Column(Modifier.weight(1f)) {
                                    PreviewImage(model.api, copy.media, Modifier.fillMaxWidth().aspectRatio(4f / 3f),
                                        contentScale = ContentScale.Fit)
                                    if (pair.status == "pending") OutlinedButton({ keep = pair to copy },
                                        modifier = Modifier.fillMaxWidth(), enabled = !model.busy) {
                                        Text("保留版本 ${index + 1}")
                                    }
                                }
                            }
                        }
                        if (pair.status == "pending") TextButton({ review(pair, "ignored") }, enabled = !model.busy) { Text("忽略") }
                        else Text(when (pair.status) {
                            "duplicate" -> "已确认重复"
                            "different" -> "已标为不同"
                            else -> "已忽略"
                        })
                    }
                }
            }
            item {
                when {
                    reading -> LinearProgressIndicator(Modifier.fillMaxWidth())
                    error.isNotEmpty() -> {
                        ErrorBanner(error)
                        TextButton({ revision++ }) { Text("重新加载") }
                    }
                    page?.optionalInt("next_cursor") != null -> TextButton({
                        cursor = page?.optionalInt("next_cursor")
                    }) { Text("加载更多") }
                    pairs.isEmpty() -> EmptyState(if (scope == "pending") "目前没有待确认的影像" else "还没有处理过的记录")
                }
            }
        }
    }

    comparison?.let { pair ->
        if (keep == null) MotionBottomSheet(onDismissRequest = { comparison = null }) { dismiss ->
            LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                item { Text(pair.title, style = MaterialTheme.typography.titleLarge) }
                items(pair.copies, key = { it.media.id }) { copy ->
                    MediaListRow(model.api, copy.media) {
                        dismiss { navigate(Destination("media", copy.media, collection = pair.copies.map { it.media })) }
                    }
                    if (copy.media.id == pair.preferred) Text("建议保留", color = MaterialTheme.colorScheme.primary)
                    Text("${copy.media.previewDateTime} · ${copy.shares} 个有效分享")
                    OutlinedButton({ keep = pair to copy }, enabled = !model.busy) { Text("保留此版本") }
                }
                item {
                    TextButton({ review(pair, "duplicate") }, enabled = !model.busy) { Text("确认重复，保留两份") }
                    TextButton({ review(pair, "different") }, enabled = !model.busy) { Text("标记为不同影像") }
                }
            }
        }
    }

    keep?.let { (pair, copy) ->
        val removed = pair.copies.first { it.media.id != copy.media.id }
        val shareNotice = if (removed.shares > 0) "它目前出现在 ${removed.shares} 个有效分享中。" else ""
        ConfirmDialog("保留此版本", "另一份影像将移入回收站。$shareNotice", "保留并移入回收站", { keep = null }) {
            keep = null
            model.run {
                model.change("/curation/duplicates/${pair.id}/keep", "POST", json("media_id" to copy.media.id))
                comparison = null
                notice = "已保留所选影像，另一份已移入回收站。"
                revision++
            }
        }
    }
}

@Composable
fun AlbumCurationScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    var scope by remember { mutableStateOf("unfiled") }
    var revision by remember { mutableIntStateOf(0) }
    var cursor by remember(scope, revision) { mutableStateOf<Int?>(null) }
    var response by remember(scope, revision) { mutableStateOf<JSONObject?>(null) }
    var groups by remember(scope, revision) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var selected by remember(scope) { mutableStateOf<Set<Int>>(emptySet()) }
    var profiles by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var choosing by remember { mutableStateOf(false) }
    var undo by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }

    LaunchedEffect(scope, revision, cursor) {
        loading = true
        error = ""
        try {
            val path = YearlyApi.query("/curation/groups", listOfNotNull("scope" to scope, cursor?.let { "before" to it.toString() }))
            val page = model.api.getObject(path, true)
            groups = (groups + page.objects("items")).distinctBy { it.getString("key") }
            response = page
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "读取整理队列失败"
        } finally {
            loading = false
        }
    }
    fun apply(action: String) {
        val ids = selected
        model.run {
            val result = model.change("/curation/batch", "POST",
                json("media_ids" to ids, "child_ids" to if (action == "add") profiles else emptySet<Int>(), "action" to action))
            selected = emptySet()
            choosing = false
            undo = result.getString("undo_token")
            revision++
        }
    }

    Column(Modifier.fillMaxSize()) {
        PageBar("整理到家人相册", close)
        LazyColumn(Modifier.weight(1f), contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Choice("范围", scope, listOf("unfiled" to "待整理", "all" to "全部影像", "handled" to "已处理")) { scope = it }
                response?.let { Text("${it.getInt("unfiled_media")} 项待整理") }
                if (undo.isNotEmpty()) TextButton({
                    model.run {
                        model.change("/curation/undo/$undo", "POST")
                        undo = ""
                        revision++
                    }
                }, enabled = !model.busy) { Text("撤销上一次整理") }
            }
            items(groups, key = { it.getString("key") }) { group ->
                val media = group.objects("items").map { Memory(it.getJSONObject("media")) }
                val ids = media.map { it.id }.toSet()
                var expanded by remember { mutableStateOf(media.size == 1) }
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(Modifier.padding(12.dp)) {
                        if (media.size > 1) {
                            val title = if (group.text("kind") == "duplicate") "相同原件" else "连续拍摄"
                            ToggleRow("$title · ${media.size} 项", ids.all { it in selected }) { checked ->
                                selected = if (checked) (selected + ids).take(300).toSet() else selected - ids
                            }
                            TextButton({ expanded = !expanded }) { Text(if (expanded) "收起" else "逐项选择") }
                        }
                        if (expanded) media.forEach { memory ->
                            Row {
                                Checkbox(memory.id in selected, { checked ->
                                    selected = if (checked) (selected + memory.id).take(300).toSet() else selected - memory.id
                                })
                                Box(Modifier.weight(1f)) {
                                    MediaListRow(model.api, memory) { navigate(Destination("media", memory, collection = media)) }
                                }
                            }
                        }
                    }
                }
            }
            item {
                when {
                    loading -> LinearProgressIndicator(Modifier.fillMaxWidth())
                    error.isNotEmpty() -> {
                        ErrorBanner(error)
                        TextButton({ revision++ }) { Text("重新加载") }
                    }
                    response?.optionalInt("next_cursor") != null -> TextButton({
                        cursor = response?.optionalInt("next_cursor")
                    }) { Text("加载更多") }
                    groups.isEmpty() -> EmptyState("暂无影像")
                }
            }
        }
        if (selected.isNotEmpty()) Surface {
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                Text("已选 ${selected.size} / 300 项")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton({ apply("done") }, enabled = !model.busy) { Text("标记已整理") }
                    TextButton({ apply("ignore") }, enabled = !model.busy) { Text("忽略") }
                    Button({ choosing = true }, enabled = !model.busy) { Text("关联档案") }
                }
            }
        }
    }

    if (choosing) MotionBottomSheet(onDismissRequest = { choosing = false }, dismissible = !model.busy) { _ ->
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { PeoplePicker(model, profiles) { profiles = it } }
            item {
                Button({ apply("add") }, Modifier.fillMaxWidth(), enabled = profiles.isNotEmpty() && !model.busy) {
                    Text("加入所选家人相册")
                }
            }
        }
    }
}
