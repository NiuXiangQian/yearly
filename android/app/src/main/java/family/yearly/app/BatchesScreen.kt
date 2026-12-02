package family.yearly.app

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

@Composable
fun BatchesScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    Column(Modifier.fillMaxSize()) {
        PageBar("批次查询", close)
        BatchesContent(model, filterVisibility = true) {
            navigate(Destination("batch", resource = it))
        }
    }
}

@Composable
fun BatchesContent(model: AppModel, filterVisibility: Boolean = false, choose: (String) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    var visibility by rememberSaveable { mutableStateOf("all") }
    val term = query.trim().take(255)
    val pages = remember(term, visibility) { NetworkPages() }
    LaunchedEffect(pages, pages.page, pages.retry, model.revision) {
        pages.load {
            if (pages.page == 1 && term.isNotEmpty()) delay(200)
            model.api.getObject(
                YearlyApi.query(
                    "/media-batches",
                    listOf("q" to term, "visibility" to visibility, "page" to pages.page.toString()),
                ),
                refresh = true,
            )
        }
    }
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        Field("搜索批次名称", query) { query = it }
        if (filterVisibility && account?.admin == true) {
            Spacer(Modifier.height(8.dp))
            Choice(
                "可见性",
                visibility,
                listOf("all" to "全部", "visible" to "未隐藏", "hidden" to "仅管理员可见"),
            ) {
                visibility = it
            }
        }
        LazyColumn(
            Modifier.weight(1f),
            contentPadding = PaddingValues(vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            items(pages.rows, key = { it.getString("name") }) { batch ->
                Surface(
                    onClick = { choose(batch.getString("name")) },
                    shape = MaterialTheme.shapes.medium,
                ) {
                    Row(
                        Modifier.fillMaxWidth().padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            BatchSummary(batch)
                        }
                        Icon(
                            Icons.Outlined.ChevronRight,
                            null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
            item { pages.Footer(if (term.isEmpty()) "还没有已命名的批次" else "没有符合条件的批次", "加载更多批次") }
        }
    }
}

@Composable
fun BatchDetailScreen(
    model: AppModel,
    name: String,
    close: () -> Unit,
    navigate: (Destination) -> Unit,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val batchQuery = listOf("name" to name)
    val pages = remember(name, model.revision) { NetworkPages() }
    var summary by remember(name) { mutableStateOf<JSONObject?>(null) }
    var error by remember { mutableStateOf("") }
    var retry by remember { mutableIntStateOf(0) }
    var settings by remember { mutableStateOf(false) }
    LaunchedEffect(name, model.revision, retry) {
        error = ""
        try {
            summary =
                model.api.getObject(
                    YearlyApi.query("/media-batches/detail", batchQuery),
                    refresh = true,
                )
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "批次读取失败"
        }
    }
    LaunchedEffect(pages, pages.page, pages.retry) {
        pages.load {
            model.api.getObject(
                YearlyApi.query(
                    "/media",
                    listOf("batch_name" to name, "page" to pages.page.toString()),
                )
            )
        }
    }
    Column(Modifier.fillMaxSize()) {
        PageBar(
            "批次详情",
            close,
            actions = {
                if (account?.admin == true && summary != null && error.isEmpty())
                    IconButton({ settings = true }) { Icon(Icons.Outlined.Tune, "批次设置") }
            },
        )
        LazyColumn(
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            val batch = summary
            if (error.isNotBlank())
                item {
                    Text(error, color = MaterialTheme.colorScheme.error)
                    TextButton({ retry++ }) { Text("重新读取批次") }
                }
            else if (batch != null) {
                item {
                    SettingsGroup("批次") {
                        Column(
                            Modifier.padding(8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            BatchSummary(batch)
                            if (batch.text("note").isNotEmpty()) Text(batch.text("note"))
                            if (account?.canWrite == true) {
                                val count = batch.getInt("shareable_count")
                                TextButton(
                                    {
                                        navigate(
                                            Destination("shares", day = "create", resource = name)
                                        )
                                    },
                                    enabled = count > 0,
                                ) {
                                    Text(if (count > 0) "分享这个批次 · $count 项可分享" else "暂无可分享的影像")
                                }
                            }
                        }
                    }
                }
            } else item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
            item { Text("批次影像", style = MaterialTheme.typography.titleMedium) }
            items(pages.rows, key = { it.getInt("id") }) { row ->
                val memory = Memory(row)
                MediaListRow(model.api, memory) {
                    navigate(Destination("media", memory, collection = pages.rows.map(::Memory)))
                }
            }
            item { pages.Footer("暂无可查看的影像", "加载更多影像") }
        }
    }
    val batch = summary
    if (settings && batch != null) {
        var hidden by remember { mutableStateOf(batch.optBoolean("hidden")) }
        var sharing by remember { mutableStateOf(batch.optBoolean("share_allowed")) }
        var note by remember { mutableStateOf(batch.text("note")) }
        var updateArchive by remember { mutableStateOf(false) }
        var archive by remember { mutableStateOf("") }
        var saving by remember { mutableStateOf(false) }
        var formError by remember { mutableStateOf("") }
        val scope = rememberCoroutineScope()
        MotionBottomSheet(onDismissRequest = { settings = false }, dismissible = !saving) { dismiss
            ->
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text("批次设置", style = MaterialTheme.typography.titleLarge)
                ToggleRow("仅管理员可见", hidden, !saving) { hidden = it }
                ToggleRow("允许链接分享", sharing, !saving) { sharing = it }
                Field("备注", note, enabled = !saving, multiline = true) { note = it }
                ToggleRow("修改本批归档日期", updateArchive, !saving) { updateArchive = it }
                if (updateArchive) DateField("归档日期（留空清除）", archive) { archive = it }
                if (formError.isNotEmpty()) Text(formError, color = MaterialTheme.colorScheme.error)
                Button(
                    {
                        saving = true
                        formError = ""
                        scope.launch {
                            try {
                                val body =
                                    json(
                                        "hidden" to hidden,
                                        "share_allowed" to sharing,
                                        "note" to note,
                                    )
                                if (updateArchive)
                                    body.put(
                                        "timeline_date",
                                        archive.ifBlank { null } ?: JSONObject.NULL,
                                    )
                                model.change(
                                    YearlyApi.query("/media-batches/settings", batchQuery),
                                    "PATCH",
                                    body,
                                )
                                dismiss {}
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (failure: Exception) {
                                formError = failure.message ?: "保存失败"
                            } finally {
                                saving = false
                            }
                        }
                    },
                    Modifier.fillMaxWidth(),
                    enabled = !saving,
                ) {
                    Text(if (saving) "正在保存…" else "保存")
                }
            }
        }
    }
}

@Composable
private fun BatchSummary(batch: JSONObject) {
    Text(
        batch.getString("name"),
        style = MaterialTheme.typography.titleMedium,
        fontWeight = FontWeight.SemiBold,
    )
    Text(
        "${batch.getInt("photo_count")} 张照片 · ${batch.getInt("video_count")} 个视频",
        style = MaterialTheme.typography.bodyMedium,
    )
    val start = batch.text("first_archive_date")
    val end = batch.text("last_archive_date")
    val range = if (start.isEmpty()) "日期未知" else if (start == end) start else "$start 至 $end"
    Text(
        "归档 · $range",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    if (batch.optBoolean("hidden") || !batch.optBoolean("share_allowed")) {
        Text(
            if (batch.optBoolean("hidden")) "仅管理员可见" else "禁止链接分享",
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.primary,
        )
    }
}

@Composable
fun MediaListRow(api: YearlyApi, memory: Memory, open: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = open)
            .padding(6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        PreviewImage(
            api,
            memory,
            Modifier.size(56.dp).clip(MaterialTheme.shapes.small),
            showBadge = false,
        )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                memory.title.ifBlank { memory.primary?.name ?: memory.label },
                style = MaterialTheme.typography.bodyMedium,
            )
            Text(
                "${typeLabel(memory.type)} · ${memory.day}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(Icons.Outlined.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

internal class NetworkPages {
    var rows by mutableStateOf<List<JSONObject>>(emptyList())
        private set

    var page by mutableIntStateOf(1)
        private set

    var retry by mutableIntStateOf(0)
        private set

    private var loading by mutableStateOf(true)
    private var error by mutableStateOf("")
    var total by mutableIntStateOf(0)
        private set
    var loadedPage by mutableIntStateOf(0)
        private set

    suspend fun load(request: suspend () -> JSONObject) {
        loading = true
        error = ""
        try {
            val result = request()
            val items = result.objects("items")
            rows = if (page == 1) items else rows + items
            total = result.getInt("total")
            loadedPage = page
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "读取失败"
        } finally {
            loading = false
        }
    }

    @Composable
    fun Footer(empty: String, more: String) {
        when {
            loading -> LinearProgressIndicator(Modifier.fillMaxWidth())
            error.isNotEmpty() -> {
                Text(error, color = MaterialTheme.colorScheme.error)
                TextButton({ retry++ }) { Text("重试") }
            }
            rows.isEmpty() -> Text(empty, color = MaterialTheme.colorScheme.onSurfaceVariant)
            rows.size < total -> TextButton({ page++ }) { Text(more) }
        }
    }
}
