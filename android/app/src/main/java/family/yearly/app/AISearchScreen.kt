package family.yearly.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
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
fun AISearchScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val list = rememberLazyListState()
    val preferences = model.getApplication<YearlyApplication>().getSharedPreferences("search-history", 0)
    val key = YearlyApi.digest(model.api.scope)
    var history by remember(key) { mutableStateOf(JSONObject(preferences.getString(key, "{}") ?: "{}").strings("queries")) }
    var query by rememberSaveable { mutableStateOf("") }
    var filters by rememberSaveable {
        mutableStateOf(model.filter.copy(byUpload = false, anchor = "", anchorMedia = null))
    }
    var submitted by remember { mutableStateOf("") }
    var chooseDates by rememberSaveable { mutableStateOf(model.filter.byUpload && (filters.year != null ||
        filters.start.isNotBlank() || filters.end.isNotBlank())) }
    var original by rememberSaveable { mutableStateOf<TimelineFilter?>(null) }
    var wordsOnly by rememberSaveable { mutableStateOf(false) }
    var textPage by remember { mutableStateOf<TimelinePage?>(null) }
    var textError by remember { mutableStateOf("") }
    var textJob by remember { mutableStateOf<Job?>(null) }
    var textFilter by remember { mutableStateOf(filters) }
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

    fun loadWords(more: Boolean) {
        textJob?.cancel()
        if (!more) textPage = null
        textError = ""
        textJob = scope.launch {
            try {
                val params = textFilter.parameters().filterNot { it.first in setOf("media_positions", "page_size") } +
                    listOf("q" to submitted, "page_size" to "20") +
                    listOfNotNull(textPage?.next?.let { "cursor" to it })
                val page = TimelinePage.parse(model.api.getObject(YearlyApi.query("/timeline", params), true))
                if (isActive) textPage = page.copy(items = (textPage?.items.orEmpty() + page.items).distinctBy { it.key })
            } catch (cancel: CancellationException) { throw cancel }
            catch (failure: Exception) { textError = failure.message ?: "文字查找失败" }
            finally { if (isActive) textJob = null }
        }
    }

    fun search(text: String, filter: TimelineFilter = filters, record: Boolean = true) {
        val term = text.trim()
        if (term.isEmpty() || term.codePointCount(0, term.length) > 200) return
        if (chooseDates) { error = "请先选择如何使用上传日期范围"; return }
        if (filter.emptyRange) { error = "年份和归档日期没有交集，请调整筛选"; return }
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
        textFilter = filter
        loadWords(false)
        scope.launch { list.scrollToItem(0) }
        searchJob = null
        if (wordsOnly || status?.optBoolean("enabled") == false) return
        searchJob = scope.launch {
            try {
                val body = json("query" to term, "child_ids" to filter.people.sorted())
                filter.uploader?.let { body.put("owner_id", it) }
                if (filter.matchAll && filter.people.size > 1) body.put("match", "all")
                if (filter.batch.isNotBlank()) body.put("batch_name", filter.batch)
                filter.restriction?.let { body.put("restriction", it.parameter) }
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

    fun locate(item: Memory) {
        preview = null
        original = model.filter
        model.applyFilter(TimelineFilter(anchorMedia = item.id))
    }
    original?.let { previous ->
        val back: () -> Unit = { original = null; model.applyFilter(previous) }
        BackHandler { back() }
        Column(Modifier.fillMaxSize()) {
            TextButton(back) { Text("返回搜索结果") }
            TimelineScreen(model, navigate, rememberLazyListState())
        }
        return
    }
    preview?.let { item ->
        BackHandler { preview = null }
        if (item.kind == "event") EventScreen(model, Destination("event", item), { preview = null }, navigate)
        else MediaScreen(model, item, { preview = null }, navigate, ::locate,
            if (resultItems.any { it.id == item.id }) resultItems else textPage?.items.orEmpty(), mapPreview = null)
        return
    }

    val filterLabels = buildList {
        filters.year?.let { add("$it 年") }
        filters.restriction?.let { add(it.label) }
        if (filters.batch.isNotBlank()) add(filters.batch)
        if (filters.people.size > 1) add(if (filters.matchAll) "全部都有" else "任意一位")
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
            label = { Text("搜画面、标题、地点或日记") },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { search(query) }),
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
            trailingIcon = {
                if (busy) TextButton({
                    searchJob?.cancel()
                    searchJob = null
                }) { Text("停止") }
                else TextButton({ search(query) }, enabled = query.isNotBlank() && !chooseDates) { Text("搜索") }
            },
        )
        if (chooseDates) {
            Text("按归档日期搜索，是否沿用上传日期范围？", Modifier.padding(horizontal = 16.dp))
            Row {
                TextButton({ chooseDates = false; error = "" }) { Text("用作归档范围") }
                TextButton({ chooseDates = false; filters = filters.copy(year = null, start = "", end = ""); error = "" }) { Text("不限日期") }
            }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            fun drop(next: TimelineFilter) {
                filters = next
                if (submitted.isNotBlank()) search(query, next, false)
            }
            if (status?.optBoolean("enabled") != false)
                FilterChip(wordsOnly, { wordsOnly = !wordsOnly; drop(filters) }, { Text("只搜文字") }, enabled = !busy)
            filters.year?.let { year -> AssistChip({ drop(filters.copy(year = null)) }, { Text("$year 年 ×") }) }
            if (filters.start.isNotBlank() || filters.end.isNotBlank())
                AssistChip({ drop(filters.copy(start = "", end = "")) }, { Text("归档范围 ×") })
            filters.people.forEach { id ->
                AssistChip({ drop(filters.copy(people = filters.people - id)) }, { Text((model.profiles.find { it.id == id }?.label ?: "档案") + " ×") })
            }
            if (filters.uploader != null) AssistChip({ drop(filters.copy(uploader = null)) }, { Text("上传人 ×") })
            if (filters.type.isNotBlank()) AssistChip({ drop(filters.copy(type = "")) }, { Text(typeLabel(filters.type) + " ×") })
            if (filters.batch.isNotBlank()) AssistChip({ drop(filters.copy(batch = "")) }, { Text(filters.batch + " ×") })
            filters.restriction?.let { r -> AssistChip({ drop(filters.copy(restriction = null)) }, { Text(r.label + " ×") }) }
        }
        BoxWithConstraints {
            val columns = ((maxWidth - 24.dp) / 145.dp).toInt().coerceIn(1, 4)
            LazyColumn(state = list, contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (query.codePointCount(0, query.length) > 200) item { ErrorBanner("搜索描述最多 200 字。") }
                if (textJob != null) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (textError.isNotBlank()) item {
                    ErrorBanner(textError)
                    TextButton({ loadWords(textPage != null) }) { Text("重试文字查找") }
                }
                textPage?.let { page ->
                    item { Text("文字命中 · ${page.total} 项", style = MaterialTheme.typography.titleMedium) }
                    val visible = page.items.filter { word -> word.kind == "event" || resultItems.none { it.id == word.id } }
                    items(visible.size, key = { "text-" + visible[it].key }) { index ->
                        val word = visible[index]
                        Row(Modifier.fillMaxWidth().clickable { preview = word }, verticalAlignment = Alignment.CenterVertically) {
                            if (word.kind == "media") PreviewImage(model.api, word, Modifier.size(84.dp, 62.dp))
                            Text((if (word.kind == "event") "日记 · " else "") + word.label + "\n" + word.day, Modifier.padding(8.dp))
                        }
                    }
                    if (page.next != null) item {
                        TextButton({ loadWords(true) }, enabled = textJob == null) { Text("更多文字命中") }
                    }
                }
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
                        Text(results?.let { "画面匹配 · ${it.total} 项" } ?: "已找到 ${resultItems.size} 项",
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
                                        TimelineCard(model.api, memory, false, false, details = false)
                                    }
                                    if (textPage?.items?.any { it.key == memory.key } == true) Text("也有文字命中", style = MaterialTheme.typography.labelSmall)
                                    if (memory.raw.has("search_hit_seconds")) {
                                        val hit = memory.raw.getDouble("search_hit_seconds").toInt()
                                        TextButton({ preview = memory }) { Text("从约 %02d:%02d 播放".format(hit / 60, hit % 60)) }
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
                } else if (!busy && error.isEmpty() && submitted.isBlank()) {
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
            chooseDates = false
            if (query.isNotBlank()) search(query, it, record = false)
        }
    }) { filterPanel = false }
}
