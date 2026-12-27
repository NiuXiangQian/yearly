package family.yearly.app

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.LastPage
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject
import kotlin.math.abs

/** Positions in the grid and the viewer refer to the entire share, not a network page. */
internal class GuestWindow(data: JSONObject, target: Int, previous: GuestWindow? = null) {
    val photos = data.getInt("media_count")
    val diaries = data.getInt("event_count")
    val total = photos + diaries
    val revision = data.getString("revision")
    val dynamic = data.getBoolean("dynamic")
    val pageCount = (total + PAGE_SIZE - 1) / PAGE_SIZE
    private val batchSize: Int = previous?.batchSize ?: data.optionalInt("next_offset") ?: total
    private val start = previous?.offset(target) ?: 0
    private val items = data.objects("items")

    init {
        require(previous == null || previous.revision == revision && previous.total == total) {
            "分享内容已变化，请重新预览。"
        }
        require(total > 0) { "没有允许展示的内容，请返回调整分享范围。" }
        val end = start + items.size
        require(revision.isNotBlank() && batchSize > 0 && target in start until end &&
            end == minOf(total, start + batchSize) && data.optionalInt("next_offset") == end.takeIf { it < total } &&
            (end == total || batchSize % PAGE_SIZE == 0)) { "分享预览不完整，请重新预览。" }
    }

    fun offset(index: Int): Int = index / batchSize * batchSize
    operator fun get(index: Int) = items.getOrNull(index - start)
    fun range(page: Int) = page * PAGE_SIZE until minOf(total, (page + 1) * PAGE_SIZE)
    companion object { const val PAGE_SIZE = 20 }
}

@Composable
internal fun GuestPreview(
    api: YearlyApi, request: ShareSubmission, useAI: Boolean, saving: Boolean,
    close: () -> Unit, confirm: (String) -> Unit,
) {
    val scope = rememberCoroutineScope()
    var window by remember { mutableStateOf<GuestWindow?>(null) }
    var index by remember { mutableIntStateOf(0) }
    var viewing by remember { mutableStateOf(false) }
    var recent by remember { mutableStateOf<Int?>(null) }
    var fetching by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var retry by remember { mutableStateOf<Int?>(null) }

    fun move(target: Int) {
        if (fetching || saving) return
        val old = window
        if (old != null && target !in 0 until old.total) return
        recent = null
        error = ""
        retry = null
        if (old?.get(target) != null) {
            index = target
            return
        }
        val fromDetail = viewing
        fetching = true
        scope.launch {
            try {
                val input = if (request.copy) JSONObject() else JSONObject(request.body.toString()).apply {
                    remove("hours")
                    remove("preview_revision")
                }
                val offset = old?.offset(target) ?: 0
                val data = api.write("${request.path}/preview?offset=$offset", "POST", input, invalidateLists = false)
                if (fromDetail && !viewing) return@launch
                try {
                    window = GuestWindow(data, target, old)
                    index = target
                } catch (invalid: Exception) {
                    viewing = false
                    window = null
                    error = invalid.message ?: "请重新预览。"
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                if (fromDetail && !viewing) return@launch
                if (old != null) retry = target
                error = failure.message ?: "预览失败"
            } finally {
                fetching = false
            }
        }
    }

    LaunchedEffect(request) { move(0) }
    val current = window
    val disabled = saving || fetching
    val recover: @Composable () -> Unit = {
        if (error.isNotBlank()) {
            Text(error, Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodySmall)
            TextButton({ move(retry ?: 0) }, enabled = !disabled) {
                Text(if (retry == null) "重新预览" else "重试加载")
            }
        }
    }
    Dialog(onDismissRequest = { if (!saving) close() }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(close, enabled = !saving) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回检查") }
                    Text("访客预览", style = MaterialTheme.typography.titleLarge)
                }
                if (current == null) {
                    Spacer(Modifier.weight(1f))
                    if (fetching) CircularProgressIndicator()
                    recover()
                    Spacer(Modifier.weight(1f))
                } else {
                    val page = index / GuestWindow.PAGE_SIZE
                    val range = current.range(page)
                    key(page) {
                        val columns = if (LocalDensity.current.fontScale > 1.35f) 3 else 4
                        val grid = rememberLazyGridState()
                        LaunchedEffect(recent) {
                            val position = recent ?: return@LaunchedEffect
                            if (position in range && grid.layoutInfo.visibleItemsInfo.none { it.key == position }) {
                                grid.scrollToItem(position - range.first + 1)
                            }
                        }
                        LazyVerticalGrid(
                            state = grid,
                            columns = GridCells.Fixed(columns),
                            modifier = Modifier.weight(1f).widthIn(max = 520.dp).fillMaxWidth()
                                .pointerInput(page, disabled) {
                                    if (disabled || current.pageCount == 1) return@pointerInput
                                    var distance = 0f
                                    val threshold = 48.dp.toPx()
                                    detectHorizontalDragGestures(
                                        onDragStart = { distance = 0f },
                                        onDragEnd = {
                                            if (abs(distance) > threshold)
                                                move(range.first + if (distance < 0) GuestWindow.PAGE_SIZE else -GuestWindow.PAGE_SIZE)
                                        },
                                    ) { _, delta -> distance += delta }
                                },
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
                            verticalArrangement = Arrangement.spacedBy(3.dp),
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            item(span = { GridItemSpan(maxLineSpan) }) { GuestSummary(current, request) }
                            items(range.count(), key = { range.first + it }) { local ->
                                val absolute = range.first + local
                                current[absolute]?.let { row ->
                                    GuestTile(api, row, absolute, recent == absolute, !disabled) {
                                        index = absolute
                                        viewing = true
                                    }
                                }
                            }
                        }
                    }
                    if (current.pageCount > 1) GuestPages(current, page, !disabled, ::move)
                    if (fetching) LinearProgressIndicator(Modifier.fillMaxWidth())
                    if (error.isNotBlank()) recover() else {
                        if (useAI) Text("用于生成文案的内容摘要将发送给站点配置的 AI 服务。",
                            Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodySmall)
                        Button({ confirm(current.revision) },
                            Modifier.widthIn(max = 520.dp).fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                            enabled = !disabled) {
                            Text(if (useAI) "确认范围，生成卡片文案" else "确认范围，创建链接")
                        }
                    }
                }
            }
        }
    }
    if (viewing && current != null) {
        GuestDetail(api, current, index, fetching, ::move, { recent = index; viewing = false }, recover)
    }
}

@Composable
private fun GuestSummary(window: GuestWindow, request: ShareSubmission) {
    val body = request.body
    val range = when {
        request.copy -> "沿用原分享的内容范围"
        body.has("batch_name") -> "批次 ${body.text("batch_name")}"
        body.has("media_ids") -> "所选 ${body.ids("media_ids").size} 项影像"
        else -> "${body.text("start_date")} 至 ${body.text("end_date")}"
    }
    val count = body.ids("profile_ids").size
    val filter = when {
        request.copy -> ""
        count == 0 -> " · 全部内容"
        else -> " · 关联所选 $count 位人物或宠物中任意一个的内容"
    }
    Column(Modifier.padding(start = 6.dp, end = 6.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text("${window.photos} 项影像 · ${window.diaries} 篇日记", style = MaterialTheme.typography.titleMedium)
        Text(range + filter, style = MaterialTheme.typography.bodySmall)
        val change = if (window.dynamic) "新加入且符合范围的内容也会展示。" else "仅展示所选影像。"
        Text("链接尚未创建。有效 ${body.getInt("hours")} 小时，持链接者无需登录。$change",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun GuestPages(window: GuestWindow, page: Int, enabled: Boolean, move: (Int) -> Unit) {
    var choosing by remember { mutableStateOf(false) }
    var group by remember { mutableStateOf<Int?>(null) }
    val range = window.range(page)
    val previous = enabled && page > 0
    val next = enabled && page + 1 < window.pageCount
    HorizontalDivider()
    Row(Modifier.widthIn(max = 490.dp).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconButton({ move(0) }, enabled = previous) { Icon(Icons.Outlined.FirstPage, "第一页") }
        IconButton({ move(range.first - GuestWindow.PAGE_SIZE) }, enabled = previous) {
            Icon(Icons.Outlined.ChevronLeft, "上一页")
        }
        Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
            TextButton({ group = null; choosing = true }, enabled = enabled, contentPadding = PaddingValues(horizontal = 2.dp)) {
                Text("${range.first + 1}–${range.last + 1} / ${window.total}", textAlign = TextAlign.Center)
                Icon(Icons.Outlined.ArrowDropDown, "跳到指定页")
            }
            DropdownMenu(expanded = choosing, onDismissRequest = { choosing = false }) {
                val first = group
                if (window.pageCount > 10 && first == null) {
                    for (start in 0 until window.pageCount step 10) {
                        val end = minOf(start + 9, window.pageCount - 1)
                        DropdownMenuItem(
                            text = { Text("第 ${window.range(start).first + 1}–${window.range(end).last + 1} 项") },
                            trailingIcon = { Icon(Icons.Outlined.ChevronRight, null) },
                            onClick = { group = start },
                        )
                    }
                } else {
                    if (first != null) DropdownMenuItem(text = { Text("返回全部范围") }, onClick = { group = null })
                    val start = first ?: 0
                    for (number in start until minOf(start + 10, window.pageCount)) {
                        val target = window.range(number)
                        DropdownMenuItem(
                            text = { Text("第 ${target.first + 1}–${target.last + 1} 项") },
                            trailingIcon = { if (number == page) Icon(Icons.Outlined.Check, "当前页") },
                            onClick = { choosing = false; move(target.first) },
                        )
                    }
                }
            }
        }
        IconButton({ move(range.last + 1) }, enabled = next) { Icon(Icons.Outlined.ChevronRight, "下一页") }
        IconButton({ move(window.range(window.pageCount - 1).first) }, enabled = next) {
            Icon(Icons.AutoMirrored.Outlined.LastPage, "最后一页")
        }
    }
}

@Composable
private fun GuestTile(api: YearlyApi, row: JSONObject, position: Int, recent: Boolean, enabled: Boolean, open: () -> Unit) {
    val memory = remember(row) { Memory(row) }
    val event = memory.kind == "event"
    val type = when {
        event -> "日记"
        memory.type == "video" -> "视频"
        memory.type == "live_photo" -> "实况照片"
        else -> "照片"
    }
    val file = row.optionalInt("thumbnail_file_id")
    val palette = MaterialTheme.colorScheme
    Box(
        Modifier.aspectRatio(1f).clip(RoundedCornerShape(5.dp))
            .background(if (event) palette.secondaryContainer else palette.surfaceVariant)
            .then(if (recent) Modifier.border(3.dp, palette.primary, RoundedCornerShape(5.dp)) else Modifier)
            .clickable(enabled = enabled, onClick = open)
            .clearAndSetSemantics {
                role = Role.Button
                contentDescription = listOf("第 ${position + 1} 项", type, row.text("day"), memory.title)
                    .filter { it.isNotBlank() }.joinToString("，")
                if (enabled) onClick { open(); true }
            },
        contentAlignment = Alignment.Center,
    ) {
        if (event) {
            Column(Modifier.fillMaxWidth().padding(8.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(Icons.AutoMirrored.Outlined.MenuBook, null, Modifier.size(18.dp), tint = palette.onSecondaryContainer)
                Text(memory.title.ifBlank { "日记" }, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    style = MaterialTheme.typography.labelMedium, color = palette.onSecondaryContainer)
            }
        } else if (file != null) {
            PreviewImage(api, memory, Modifier.fillMaxSize(), showBadge = false, fileId = file, showRetry = false)
            if (memory.type == "video" || memory.type == "live_photo") {
                Icon(if (memory.type == "video") Icons.Outlined.PlayArrow else Icons.Outlined.MotionPhotosOn, null,
                    Modifier.align(Alignment.BottomEnd).padding(4.dp).background(Color.Black.copy(alpha = .68f), CircleShape)
                        .padding(4.dp).size(14.dp), tint = Color.White)
            }
        } else Icon(Icons.Outlined.Image, null)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GuestDetail(
    api: YearlyApi, window: GuestWindow, index: Int, fetching: Boolean, move: (Int) -> Unit,
    close: () -> Unit, recover: @Composable () -> Unit,
) {
    val pager = rememberPagerState(initialPage = index) { window.total }
    val scope = rememberCoroutineScope()
    val current = pager.settledPage
    var fullScreen by remember { mutableStateOf(false) }
    val isEvent = window[current]?.text("kind") == "event"
    LaunchedEffect(isEvent) { if (isEvent) fullScreen = false }
    // Swiping back to the last loaded item also clears a failed next-page request.
    LaunchedEffect(current) { move(current) }
    Dialog({ if (fullScreen) fullScreen = false else close() },
        DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize(), color = Color.Black, contentColor = Color.White) {
            Column(Modifier.fillMaxSize().then(if (fullScreen) Modifier else Modifier.safeDrawingPadding()),
                horizontalAlignment = Alignment.CenterHorizontally) {
                if (!fullScreen) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(close) { Icon(Icons.Outlined.Close, "关闭预览") }
                    Text(window[current]?.text("day").orEmpty(), Modifier.weight(1f),
                        textAlign = TextAlign.Center)
                    if (isEvent) Spacer(Modifier.width(48.dp)) else EnterMediaFullScreen { fullScreen = true }
                }
                HorizontalPager(pager, Modifier.weight(1f).fillMaxWidth(), userScrollEnabled = !fetching) { page ->
                    val row = window[page]
                    if (row == null) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            if (fetching) CircularProgressIndicator(color = Color.White)
                        }
                    } else if (row.text("kind") == "event") {
                        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp)) {
                            Text(row.text("title").ifBlank { "日记" }, style = MaterialTheme.typography.headlineSmall)
                            Text(row.text("content"), style = MaterialTheme.typography.bodyLarge)
                        }
                    } else GuestPhoto(api, row, active = current == page, fullScreen = fullScreen) { fullScreen = !fullScreen }
                }
                recover()
                if (!fullScreen) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center) {
                    IconButton({ scope.launch { pager.animateScrollToPage(current - 1) } },
                        enabled = !fetching && current > 0) { Icon(Icons.Outlined.ChevronLeft, "上一项") }
                    Text("${current + 1} / ${window.total}", Modifier.padding(horizontal = 16.dp))
                    IconButton({ scope.launch { pager.animateScrollToPage(current + 1) } },
                        enabled = !fetching && current + 1 < window.total) { Icon(Icons.Outlined.ChevronRight, "下一项") }
                }
            }
            if (fullScreen) ExitMediaFullScreen { fullScreen = false }
        }
    }
}

@Composable
private fun GuestPhoto(api: YearlyApi, row: JSONObject, active: Boolean, fullScreen: Boolean, onPhotoTap: () -> Unit) {
    val memory = remember(row) { Memory(row) }
    val fileId = row.optionalInt("thumbnail_file_id")
    val video = memory.type == "video"
    val live = memory.type == "live_photo"
    var play by remember(active, memory.id) { mutableStateOf(false) }
    var url by remember(active, memory.id) { mutableStateOf<String?>(null) }
    var error by remember(active, memory.id) { mutableStateOf("") }
    LaunchedEffect(play, active, memory.id) {
        url = null
        if (!play || !active) return@LaunchedEffect
        error = ""
        try {
            val motion = if (live) Memory(api.getObject("/media/${memory.id}", true)).motion?.id else fileId
            val source = requireNotNull(motion) { "暂时没有可播放的预览。" }
            url = requireNotNull(api.resource(memory.id, source, "preview", true).url) { "视频预览暂时不可用，请重试。" }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "暂时没有可播放的预览。"
            play = false
        }
    }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            val source = url
            if (source != null && play && active) {
                NativePlayer(source, rendered = true, onFirstFrame = {}, onEnd = {},
                    onError = { error = it; play = false }, controls = true, loopVideo = video)
            } else if (fileId != null) {
                val image = Modifier.fillMaxSize().then(if (!video && !live) Modifier.clickable(onClick = onPhotoTap) else Modifier)
                PreviewImage(api, memory, image, if (video || !active) "thumbnail" else "preview",
                    showBadge = false, contentScale = ContentScale.Fit, backdrop = Color.Black, fileId = fileId)
                if (play) CircularProgressIndicator(color = Color.White)
            } else Text("影像预览暂时不可用")
        }
        if ((video || live) && (!fullScreen || url == null || !play)) {
            TextButton({ play = !play }, colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) {
                Text(if (play) "返回静态画面" else if (video) "播放视频" else "播放实况照片")
            }
            if (error.isNotBlank()) Text(error, style = MaterialTheme.typography.bodySmall)
        }
        if (!fullScreen) Column(Modifier.heightIn(max = 100.dp).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            if (memory.title.isNotBlank()) Text(memory.title, style = MaterialTheme.typography.titleMedium)
            row.objects("child_ages").forEach {
                Text(it.text("name") + " · " + it.text("age"), style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}
