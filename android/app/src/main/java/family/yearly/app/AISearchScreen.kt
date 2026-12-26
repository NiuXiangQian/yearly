package family.yearly.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.FilterList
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
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

internal data class SearchResults(val id: String, val page: Int, val total: Int, val pageSize: Int, val items: List<Memory>) {
    val next get() = (page + 1).takeIf { page * pageSize < total }
}

private fun JSONObject.results() = SearchResults(
    getString("search_id"), getInt("page"), getInt("total"), getInt("page_size"), objects("items").map(::Memory),
)

// Keep the earliest slot for each typed key. A stream can enrich a literal hit
// with a video timestamp without moving it or dropping a diary with the same id.
internal fun mergeSearchHits(
    previous: List<Memory>, text: List<Memory>, scenes: List<Memory>, withdrawn: Set<String> = emptySet(),
): List<Memory> {
    val available = linkedMapOf<String, Memory>()
    text.forEach { if (it.key !in withdrawn) available[it.key] = it }
    scenes.forEach { available[it.key] = it }
    return previous.mapNotNull { available.remove(it.key) } + available.values
}

class SearchSession {
    internal val ordered = mutableStateOf<List<Memory>>(emptyList())
    internal val withdrawn = mutableSetOf<String>()
    internal val textPage = mutableStateOf<TimelinePage?>(null)
    internal val results = mutableStateOf<SearchResults?>(null)
    internal val streamed = mutableStateOf<List<Memory>>(emptyList())
    internal val preview = mutableStateOf<Memory?>(null)
}

@Composable
fun AISearchScreen(model: AppModel, session: SearchSession, close: () -> Unit, navigate: (Destination) -> Unit) {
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
    var submitted by rememberSaveable { mutableStateOf("") }
    var chooseDates by rememberSaveable { mutableStateOf(model.filter.byUpload && (filters.year != null ||
        filters.start.isNotBlank() || filters.end.isNotBlank())) }
    var wordsOnly by rememberSaveable { mutableStateOf(false) }
    var textPage by session.textPage
    var textError by remember { mutableStateOf("") }
    var textJob by remember { mutableStateOf<Job?>(null) }
    var textFilter by rememberSaveable { mutableStateOf(filters) }
    var filterPanel by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<JSONObject?>(null) }
    var statusRevision by remember { mutableIntStateOf(0) }
    var searchJob by remember { mutableStateOf<Job?>(null) }
    var pageJob by remember { mutableStateOf<Job?>(null) }
    var stage by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var pageError by remember { mutableStateOf("") }
    var expired by remember { mutableStateOf(false) }
    var ordered by session.ordered
    var stopped by rememberSaveable { mutableStateOf(false) }
    var streamed by session.streamed
    var results by session.results
    var preview by session.preview
    val busy = searchJob != null || textJob != null
    val displaying = submitted.isNotBlank() || textPage != null || busy || stopped
    fun merge() {
        ordered = mergeSearchHits(ordered, textPage?.items.orEmpty(), results?.items ?: streamed, session.withdrawn)
        if (preview?.key in session.withdrawn) preview = null
    }
    fun cancel() {
        searchJob?.cancel(); searchJob = null
        textJob?.cancel(); textJob = null
        pageJob?.cancel(); pageJob = null
    }
    fun reset() {
        cancel()
        session.withdrawn.clear()
        submitted = ""; stopped = false
        textPage = null; results = null; ordered = emptyList(); streamed = emptyList()
        textError = ""; error = ""; pageError = ""; expired = false
    }

    LaunchedEffect(statusRevision) {
        try {
            status = model.api.getObject("/ai-search/status", true)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // An unavailable status request does not prevent exact batch searches.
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
                    (if (!wordsOnly && status?.optBoolean("enabled") != false && submitted.isNotBlank())
                        listOf("include_search_text" to "true") else emptyList()) +
                    listOfNotNull(textPage?.next?.let { "cursor" to it })
                val page = TimelinePage.parse(model.api.getObject(YearlyApi.query("/timeline", params), true))
                if (isActive) {
                    textPage = page.copy(items = (textPage?.items.orEmpty() + page.items).distinctBy { it.key })
                    merge()
                }
            } catch (cancel: CancellationException) { throw cancel }
            catch (failure: Exception) { if (isActive) textError = failure.message ?: "文字查找失败" }
            finally { if (isActive) textJob = null }
        }
    }

    fun search(text: String, filter: TimelineFilter = filters, record: Boolean = true) {
        val term = text.trim()
        if (term.codePointCount(0, term.length) > 200) return
        if (term.isBlank() && filter.people.isEmpty() && filter.type.isBlank() && filter.batch.isBlank() &&
            filter.uploader == null && filter.year == null && filter.start.isBlank() && filter.end.isBlank() && filter.restriction == null) {
            reset(); return
        }
        if (chooseDates) { error = "请先选择如何使用上传日期范围"; return }
        if (filter.emptyRange) { error = "年份和归档日期没有交集，请调整筛选"; return }
        focus.clearFocus()
        reset()
        submitted = term
        stage = ""
        if (record && term.isNotEmpty()) {
            history = (listOf(term) + history).distinct().take(8)
            preferences.edit().putString(key, json("queries" to history).toString()).apply()
        }
        textFilter = filter
        loadWords(false)
        scope.launch { list.scrollToItem(0) }
        searchJob = null
        if (term.isEmpty() || wordsOnly || status?.optBoolean("enabled") == false) return
        searchJob = scope.launch {
            try {
                val body = json("query" to term, "child_ids" to filter.people.sorted())
                filter.uploader?.let { body.put("owner_id", it) }
                if (filter.matchAll && filter.people.size > 1) body.put("match", "all")
                if (filter.batch.isNotBlank()) body.put("batch_name", filter.batch)
                filter.restriction?.let { body.put("restriction", it.parameter) }
                if (filter.type.isNotBlank()) body.put("media_type", filter.type)
                filter.dateParameters(upload = false).forEach { (name, value) -> body.put(name, value) }
                val first = model.api.searchMemories(body, onStage = { if (isActive) stage = it }) { item ->
                    if (isActive && streamed.none { it.id == item.id }) {
                        streamed = streamed + item
                        merge()
                    }
                }.results()
                if (isActive) {
                    session.withdrawn += streamed.map { it.key } - first.items.map { it.key }.toSet()
                    results = first
                    streamed = emptyList()
                    merge()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                if (isActive) error = failure.message ?: "搜索失败，请重试"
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
                if (isActive && page.id == current.id) {
                    if (page.page == 1) {
                        session.withdrawn += current.items.map { it.key } - page.items.map { it.key }.toSet()
                        results = page
                    } else {
                        results = page.copy(items = (current.items + page.items).distinctBy { it.id })
                    }
                    merge()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                if (!isActive) return@launch
                expired = failure is ApiFailure && failure.status == 410
                pageError = if (expired) "搜索结果已过期" else failure.message ?: "加载结果失败"
            } finally {
                if (isActive) pageJob = null
            }
        }
    }

    fun locate(item: Memory) = navigate(Destination("archive", item = item))
    preview?.let { item ->
        BackHandler { preview = null }
        if (item.kind == "event") EventScreen(model, Destination("event", item), { preview = null }, navigate)
        else MediaScreen(model, item, { preview = null }, navigate, ::locate,
            ordered.filter { it.kind == "media" }, mapPreview = null)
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
        PageBar(filterLabels.joinToString(" · ").ifBlank { "搜索" }, close, closeLabel = "关闭", actions = {
            IconButton({ focus.clearFocus(); filterPanel = true }) {
                Icon(Icons.Outlined.FilterList, "搜索筛选")
            }
        })
        OutlinedTextField(
            query, {
                if (it.trim() != submitted && (displaying || error.isNotEmpty())) reset()
                query = it
            },
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            singleLine = true,
            label = { Text("搜人物、地点、画面或日记") },
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { search(query) }),
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
            trailingIcon = {
                if (busy) TextButton({
                    cancel()
                    stopped = true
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
                if (displaying || query.isNotBlank() || next.type.isNotEmpty()) search(query, next, false)
            }
            if (displaying || filters.type.isNotBlank()) {
                listOf("", "photo", "video", "live_photo").forEach { type ->
                    FilterChip(filters.type == type, { drop(filters.copy(type = type)) },
                        { Text(if (type.isBlank()) "全部" else typeLabel(type)) })
                }
            }
            if (status?.optBoolean("enabled") != false)
                FilterChip(wordsOnly, { wordsOnly = !wordsOnly; drop(filters) }, { Text("只搜文字") })
            filters.year?.let { year -> AssistChip({ drop(filters.copy(year = null)) }, { Text("$year 年 ×") }) }
            if (filters.start.isNotBlank() || filters.end.isNotBlank())
                AssistChip({ drop(filters.copy(start = "", end = "")) }, { Text("归档范围 ×") })
            filters.people.forEach { id ->
                AssistChip({ drop(filters.copy(people = filters.people - id)) }, { Text((model.profiles.find { it.id == id }?.label ?: "档案") + " ×") })
            }
            if (filters.uploader != null) AssistChip({ drop(filters.copy(uploader = null)) }, { Text("上传人 ×") })
            if (filters.batch.isNotBlank()) AssistChip({ drop(filters.copy(batch = "")) }, { Text(filters.batch + " ×") })
            filters.restriction?.let { r -> AssistChip({ drop(filters.copy(restriction = null)) }, { Text(r.label + " ×") }) }
        }
        val columns = when {
            LocalDensity.current.fontScale >= 1.9f -> 1
            LocalDensity.current.fontScale >= 1.4f -> 2
            else -> 3
        }
        LazyColumn(state = list, contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            if (query.codePointCount(0, query.length) > 200) item { ErrorBanner("搜索描述最多 200 字。") }
            if (error.isNotBlank()) item {
                ErrorBanner(error)
                if (submitted.isNotBlank()) TextButton({ search(submitted, record = false) }) { Text("重试画面搜索") }
            }
            if (textError.isNotBlank()) item {
                ErrorBanner(textError)
                TextButton({ loadWords(textPage != null) }) { Text("重试文字查找") }
            }
            if (displaying) {
                item("progress") {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp).heightIn(min = 44.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (busy) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        val count = ordered.size
                        val progress = when {
                            stopped -> "搜索已停止"
                            busy && count > 0 -> "已找到 $count 项 · 正在查找更多"
                            busy && stage == "matching" -> "正在查找相关画面"
                            busy -> "正在搜索"
                            error.isNotEmpty() || textError.isNotEmpty() || pageError.isNotEmpty() ->
                                if (count > 0) "已显示 $count 项 · 未完成" else "搜索未完成"
                            count == 0 -> "没有找到相关内容，试试放宽筛选。"
                            results?.next != null || textPage?.next != null -> "已显示 $count 项"
                            else -> "$count 项"
                        }
                        Text(progress, style = MaterialTheme.typography.bodyMedium)
                        if (stopped) TextButton({ search(submitted, record = false) }) { Text("继续搜索") }
                    }
                }
                val rows = ordered.chunked(columns)
                items(rows.size, key = { rows[it].first().key }) { index ->
                    SearchResultRow(model.api, rows[index], columns, { preview = it }, ::locate)
                }
                item("search-footer") {
                    if (!stopped) {
                        if (pageJob != null) LinearProgressIndicator(Modifier.fillMaxWidth())
                        if (pageError.isNotEmpty()) {
                            ErrorBanner(pageError)
                            TextButton({ if (expired) search(submitted, record = false) else loadNext() }) {
                                Text(if (expired) "重新搜索" else "重试加载")
                            }
                        } else if (results?.next != null) {
                            LaunchedEffect(results?.next) { loadNext() }
                            TextButton(::loadNext) { Text("加载更多画面") }
                        }
                        if (textPage?.next != null && textError.isEmpty()) {
                            LaunchedEffect(textPage?.next) { if (textJob == null) loadWords(true) }
                            TextButton({ loadWords(true) }, enabled = textJob == null) { Text("加载更多匹配") }
                        }
                    }
                }
            } else {
                if (status?.optBoolean("enabled") == false || status?.optInt("indexed") == 0) item {
                    Text(if (status?.optBoolean("enabled") == true) "画面正在整理中，仍可搜人物和文字。" else "智能搜索未启用，仍可搜文字或按人物筛选。",
                        Modifier.padding(horizontal = 16.dp))
                    TextButton({ statusRevision++ }) { Text("重新检查") }
                }
                val recent = history.filter { query.isBlank() || it.contains(query.trim(), ignoreCase = true) }
                if (recent.isNotEmpty()) item {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("最近搜索", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                        TextButton({ history = emptyList(); preferences.edit().remove(key).apply() }) { Text("清空") }
                    }
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        recent.forEach { word -> SuggestionChip({ query = word; search(word) }, { Text(word, maxLines = 1) }) }
                    }
                }
                val people = model.profiles.filter { it.label.contains(query.trim(), true) || it.name.contains(query.trim(), true) }
                if (people.isNotEmpty()) item {
                    SearchHeading("人物与宠物")
                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        people.forEach { person ->
                            Column(Modifier.width(76.dp).clickable {
                                query = ""
                                filters = filters.copy(people = setOf(person.id))
                                search("", filters, false)
                            }, horizontalAlignment = Alignment.CenterHorizontally) {
                                FamilyPortrait(model, person, Modifier.size(60.dp), CircleShape)
                                Text(person.label, Modifier.padding(top = 6.dp), style = MaterialTheme.typography.bodyMedium,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
                if (query.isBlank()) {
                    item {
                        SearchHeading("常用分类")
                        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            listOf("视频" to "video", "实况" to "live_photo", "自拍" to "", "风景" to "").forEach { (label, type) ->
                                SuggestionChip({
                                    if (type.isBlank()) { query = label; search(label) }
                                    else { filters = filters.copy(type = type); search("", filters, false) }
                                }, { Text(label) })
                            }
                        }
                    }
                    val covers = model.memories.asSequence().take(120).filter { it.kind == "media" && it.primary != null }
                        .mapNotNull { photo ->
                            listOf(photo.raw.text("batch_name"), photo.raw.text("location_name"), photo.raw.strings("tags").firstOrNull().orEmpty(), photo.title)
                                .firstOrNull { it.isNotBlank() && it.length <= 24 }?.let { it to photo }
                        }.distinctBy { it.first }.take(4).toList()
                    if (covers.isNotEmpty()) {
                        item { SearchHeading("探索回忆") }
                        val sections = covers.chunked(minOf(2, columns))
                        items(sections.size) { i ->
                            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp),
                                horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                                sections[i].forEach { (label, photo) ->
                                    Box(Modifier.weight(1f).aspectRatio(1.42f).clip(MaterialTheme.shapes.medium)
                                        .clickable { query = label; search(label) }) {
                                        PreviewImage(model.api, photo, Modifier.fillMaxSize(), showBadge = false)
                                        Surface(Modifier.align(Alignment.BottomStart).padding(8.dp), shape = MaterialTheme.shapes.small,
                                            color = MaterialTheme.colorScheme.surface.copy(alpha = .9f)) {
                                            Text(label, Modifier.padding(horizontal = 8.dp, vertical = 4.dp), maxLines = 1,
                                                overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelLarge)
                                        }
                                    }
                                }
                                if (columns > 1 && sections[i].size == 1) Spacer(Modifier.weight(1f))
                            }
                        }
                    } else item {
                        SearchHeading("试试这样搜")
                        listOf("在草地上奔跑的小狗", "吹生日蜡烛的视频", "去年夏天在海边玩沙").forEach { word ->
                            TextButton({ query = word; search(word) }) { Text(word) }
                        }
                    }
                }
            }
        }
    }
    if (filterPanel) FilterSheet(model, account?.admin == true, initial = filters, search = true, apply = {
        if (filters != it || chooseDates) {
            filters = it
            chooseDates = false
            search(query, it, record = false)
        }
    }) { filterPanel = false }
}

@Composable
private fun SearchHeading(label: String) {
    Text(label, Modifier.padding(start = 16.dp, top = 16.dp, bottom = 10.dp), style = MaterialTheme.typography.titleMedium)
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun SearchResultRow(api: YearlyApi, items: List<Memory>, columns: Int, open: (Memory) -> Unit, locate: (Memory) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 5.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        items.forEach { memory ->
            Box(Modifier.weight(1f).combinedClickable(
                onClick = { open(memory) }, onLongClickLabel = if (memory.kind == "media") "在时间线查看" else null,
                onLongClick = if (memory.kind == "media") ({ locate(memory) }) else null,
            )) {
                TimelineCard(api, memory, selected = false, byUpload = false, details = false)
                if (memory.raw.has("search_hit_seconds")) {
                    val hit = memory.raw.getDouble("search_hit_seconds").toInt()
                    Surface(Modifier.align(Alignment.TopStart).padding(4.dp), shape = MaterialTheme.shapes.small,
                        color = MaterialTheme.colorScheme.surface.copy(alpha = .9f)) {
                        Text("▶ %02d:%02d".format(hit / 60, hit % 60), Modifier.padding(4.dp), style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }
        repeat(columns - items.size) { Spacer(Modifier.weight(1f)) }
    }
}
