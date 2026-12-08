package family.yearly.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FilterList
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

private data class SearchResults(val id: String, val page: Int, val total: Int, val pageSize: Int, val items: List<Memory>) {
    val next get() = (page + 1).takeIf { page * pageSize < total }
}

private fun JSONObject.results() = SearchResults(
    getString("search_id"), getInt("page"), getInt("total"), getInt("page_size"), objects("items").map(::Memory),
)

@Composable
fun AISearchScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit, locate: (Memory) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val list = rememberLazyListState()
    val preferences = model.getApplication<YearlyApplication>().getSharedPreferences("search-history", 0)
    val key = YearlyApi.digest(model.api.scope)
    var history by remember(key) { mutableStateOf(JSONObject(preferences.getString(key, "{}") ?: "{}").strings("queries")) }
    var query by rememberSaveable { mutableStateOf("") }
    var filters by rememberSaveable {
        mutableStateOf(model.filter.copy(batch = "", year = null, restriction = null, byUpload = false, anchor = "", anchorMedia = null))
    }
    var submitted by remember { mutableStateOf("") }
    var filterPanel by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<JSONObject?>(null) }
    var statusRevision by remember { mutableIntStateOf(0) }
    var searchJob by remember { mutableStateOf<Job?>(null) }
    var pageJob by remember { mutableStateOf<Job?>(null) }
    var stage by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var pageError by remember { mutableStateOf("") }
    var expired by remember { mutableStateOf(false) }
    var elapsed by remember { mutableIntStateOf(0) }
    var streamed by remember { mutableStateOf<List<Memory>>(emptyList()) }
    var results by remember { mutableStateOf<SearchResults?>(null) }
    var preview by remember { mutableStateOf<Memory?>(null) }
    val busy = searchJob != null
    val resultItems = results?.items ?: streamed

    LaunchedEffect(statusRevision) {
        try {
            status = model.api.getObject("/ai-search/status", true)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // An unavailable status request does not prevent exact batch searches.
        }
    }
    LaunchedEffect(busy) {
        if (!busy) return@LaunchedEffect
        val start = android.os.SystemClock.elapsedRealtime()
        while (isActive) {
            delay(1_000)
            elapsed = ((android.os.SystemClock.elapsedRealtime() - start) / 1_000).toInt()
        }
    }

    fun search(text: String, filter: TimelineFilter = filters, record: Boolean = true) {
        val term = text.trim()
        if (term.isEmpty() || term.codePointCount(0, term.length) > 200 || status?.optBoolean("enabled") == false) return
        focus.clearFocus()
        searchJob?.cancel()
        pageJob?.cancel()
        pageJob = null
        submitted = term
        stage = ""
        elapsed = 0
        error = ""
        pageError = ""
        expired = false
        results = null
        streamed = emptyList()
        if (record) {
            history = (listOf(term) + history).distinct().take(8)
            preferences.edit().putString(key, json("queries" to history).toString()).apply()
        }
        searchJob = scope.launch {
            list.scrollToItem(0)
            try {
                val body = json("query" to term, "child_ids" to filter.people.sorted())
                filter.uploader?.let { body.put("owner_id", it) }
                if (filter.type.isNotBlank()) body.put("media_type", filter.type)
                filter.dateParameters(upload = false).forEach { (name, value) -> body.put(name, value) }
                results = model.api.searchMemories(body, onStage = { stage = it }) { item ->
                    if (streamed.none { it.id == item.id }) streamed = streamed + item
                }.results()
                streamed = emptyList()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                error = failure.message ?: "搜索失败，请重试"
            } finally {
                if (isActive) searchJob = null
            }
        }
    }

    fun loadNext() {
        val current = results ?: return
        val next = current.next ?: return
        if (pageJob != null || searchJob != null) return
        pageError = ""
        pageJob = scope.launch {
            try {
                val page = model.api.getObject("/ai-search/results/${current.id}?page=$next", true).results()
                if (page.id == current.id) results = page.copy(items = (current.items + page.items).distinctBy { it.id })
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                expired = failure is ApiFailure && failure.status == 410
                pageError = if (expired) "搜索结果已过期" else failure.message ?: "加载结果失败"
            } finally {
                if (isActive) pageJob = null
            }
        }
    }

    preview?.let { item ->
        BackHandler { preview = null }
        MediaScreen(model, item, { preview = null }, navigate, locate, resultItems, mapPreview = null)
        return
    }

    val filterLabels = buildList {
        addAll(model.profiles.filter { it.id in filters.people }.map { it.label })
        filters.uploader?.let { id ->
            add(model.uploaders.firstOrNull { it.optInt("id") == id }?.let { it.text("nickname").ifBlank { it.text("username") } } ?: "已选上传人")
        }
        if (filters.type.isNotEmpty()) add(typeLabel(filters.type))
        if (filters.start.isNotEmpty() || filters.end.isNotEmpty()) add(listOf(filters.start, filters.end).filter(String::isNotEmpty).joinToString(" 至 "))
    }
    Column(Modifier.fillMaxSize().imePadding()) {
        PageBar(filterLabels.joinToString(" · ").ifBlank { "全部影像" }, close, closeLabel = "关闭", actions = {
            IconButton({ focus.clearFocus(); filterPanel = true }, enabled = !busy) {
                Icon(Icons.Outlined.FilterList, "搜索筛选")
            }
        })
        OutlinedTextField(
            query, { query = it },
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            singleLine = true,
            label = { Text("描述想找的画面") },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { search(query) }),
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
            trailingIcon = {
                if (busy) TextButton({
                    searchJob?.cancel()
                    searchJob = null
                }) { Text("停止") }
                else TextButton({ search(query) }, enabled = query.isNotBlank() && status?.optBoolean("enabled") != false) { Text("搜索") }
            },
        )
        BoxWithConstraints {
            val columns = ((maxWidth - 24.dp) / 145.dp).toInt().coerceIn(1, 4)
            LazyColumn(state = list, contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (query.codePointCount(0, query.length) > 200) item { ErrorBanner("搜索描述最多 200 字。") }
                if (busy) item {
                    val progress = when (stage) {
                        "understanding" -> "正在理解描述"
                        "matching" -> "正在查找候选影像"
                        else -> "正在准备搜索"
                    }
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text("$progress · 已等待 $elapsed 秒")
                }
                if (error.isNotBlank()) item {
                    ErrorBanner(error)
                    TextButton({ search(submitted, record = false) }) { Text("重试搜索") }
                }
                if (resultItems.isNotEmpty() || results != null) {
                    item {
                        Text(results?.let { "找到 ${it.total} 项相关回忆" } ?: "已找到 ${resultItems.size} 项",
                            style = MaterialTheme.typography.titleMedium)
                        Text("“$submitted”", style = MaterialTheme.typography.bodySmall)
                        if (resultItems.isEmpty()) Text("没有找到相关影像，试试其他描述或放宽筛选。")
                    }
                    val rows = resultItems.chunked(columns)
                    items(rows.size, key = { rows[it].first().id }) { index ->
                        val row = rows[index]
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            row.forEach { memory ->
                                Column(Modifier.weight(1f)) {
                                    Box(Modifier.clickable { preview = memory }) {
                                        TimelineCard(model.api, memory, false, false, null, details = false)
                                    }
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Column(Modifier.weight(1f)) {
                                            Text(memory.day, style = MaterialTheme.typography.bodySmall)
                                            Text(memory.uploader, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                                style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        }
                                        IconButton({ locate(memory) }) { Icon(Icons.Outlined.MyLocation, "在时间线查看") }
                                    }
                                }
                            }
                            repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                        }
                    }
                    item("search-footer") {
                        when {
                            pageJob != null -> LinearProgressIndicator(Modifier.fillMaxWidth())
                            pageError.isNotEmpty() -> {
                                ErrorBanner(pageError)
                                TextButton({
                                    if (expired) search(submitted, record = false) else loadNext()
                                }) { Text(if (expired) "重新搜索" else "重试加载") }
                            }
                            results?.next != null -> {
                                LaunchedEffect(results?.next) { loadNext() }
                                TextButton(::loadNext) { Text("加载更多结果") }
                            }
                        }
                    }
                } else if (!busy && error.isEmpty()) {
                    if (status?.optBoolean("enabled") == false || status?.optInt("indexed") == 0) item {
                        Text(if (status?.optBoolean("enabled") == true) "影像正在准备中" else "智能搜索尚未开启")
                        TextButton({ statusRevision++ }) { Text("重新检查") }
                    }
                    val recent = history.filter { query.isBlank() || it.contains(query.trim(), ignoreCase = true) }
                    if (recent.isNotEmpty()) item {
                        Text("最近搜索", style = MaterialTheme.typography.titleMedium)
                        recent.forEach { word -> TextButton({ query = word; search(word) }) { Text(word) } }
                    }
                    item {
                        Text("试试这样搜", style = MaterialTheme.typography.titleMedium)
                        listOf("在草地上奔跑的小狗", "吹生日蜡烛的视频", "穿黄色雨衣踩水坑").forEach { word ->
                            TextButton({ query = word; search(word) }) { Text(word) }
                        }
                    }
                }
            }
        }
    }
    if (filterPanel) FilterSheet(model, account?.admin == true, initial = filters, search = true, apply = {
        if (filters != it) {
            filters = it
            if (query.isNotBlank()) search(query, it, record = false)
        }
    }) { filterPanel = false }
}
