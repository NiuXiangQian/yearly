package family.yearly.app

import kotlinx.coroutines.launch
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshContainer
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first

@Composable
fun PreviewImage(
    api: YearlyApi,
    memory: Memory,
    modifier: Modifier = Modifier,
    purpose: String = "thumbnail",
    showBadge: Boolean = true,
    contentScale: ContentScale = ContentScale.Crop,
    backdrop: Color = MaterialTheme.colorScheme.surfaceVariant,
) {
    var retry by remember(memory.key) { mutableIntStateOf(0) }
    val resource by rememberPreviewResource(api, memory.id, memory.primary?.id, purpose, retry)
    var imageFailed by remember(memory.key, retry) { mutableStateOf(false) }
    Box(
        modifier.background(backdrop),
        contentAlignment = Alignment.Center,
    ) {
        val url = resource?.url
        if (url != null && !imageFailed) {
            AsyncImage(
                rememberPreviewImageRequest(api, memory.id, memory.primary?.id, url, purpose),
                memory.label,
                Modifier.fillMaxSize(),
                contentScale = contentScale,
                onError = { if (retry == 0) retry++ else imageFailed = true },
            )
        } else {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(
                    if (memory.type == "video") Icons.Outlined.Videocam else Icons.Outlined.Image,
                    null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (resource != null)
                    TextButton({ retry++ }) {
                        Text("重试预览", style = MaterialTheme.typography.labelSmall)
                    }
                else CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            }
        }
        if (showBadge && (memory.type == "video" || memory.type == "live_photo")) {
            Surface(
                Modifier.align(Alignment.BottomEnd).padding(8.dp),
                shape = androidx.compose.foundation.shape.CircleShape,
                color = androidx.compose.ui.graphics.Color.Black.copy(alpha = .75f),
            ) {
                Row(Modifier.padding(horizontal = 7.dp, vertical = 5.dp), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        if (memory.type == "video") Icons.Outlined.PlayArrow
                        else Icons.Outlined.MotionPhotosOn,
                        null,
                        Modifier.size(14.dp),
                        tint = androidx.compose.ui.graphics.Color.White,
                    )
                    val badge = if (memory.type == "video") memory.videoDuration else "LIVE"
                    if (badge != null) Text(badge, color = androidx.compose.ui.graphics.Color.White, style = MaterialTheme.typography.labelSmall)
                }
            }
        }
    }
}

@Composable
fun TimelineScreen(
    model: AppModel, navigate: (Destination) -> Unit, listState: LazyListState,
) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        TimelineContent(model, navigate, listState, maxWidth)
    }
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)
@Composable
private fun TimelineContent(
    model: AppModel, navigate: (Destination) -> Unit, listState: LazyListState, width: Dp,
) {
    val observedAccount by model.api.account.collectAsStateWithLifecycle()
    val account = observedAccount ?: return
    var filtering by remember { mutableStateOf(false) }
    var locating by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var sorting by remember { mutableStateOf(false) }
    var yearMenu by remember { mutableStateOf(false) }
    LaunchedEffect(model.filter.byUpload, model.api.scope) {
        try {
            model.loadYears()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Keep the timeline usable and offer a retry in the year menu.
        }
    }
    var selected by rememberSaveable { mutableStateOf<Set<Int>>(emptySet()) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selectionQuery by rememberSaveable { mutableIntStateOf(model.filter.hashCode()) }
    var collapsedMonths by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    var expandedDays by rememberSaveable { mutableStateOf<Map<String, Boolean>>(emptyMap()) }
    var expandAllDays by rememberSaveable { mutableStateOf(false) }
    var dayMenu by remember { mutableStateOf<String?>(null) }
    var deleteSelection by remember { mutableStateOf(false) }
    val listDragged by listState.interactionSource.collectIsDraggedAsState()
    val filter = model.filter
    val groups = remember(model.memories, filter.byUpload) {
        model.memories.groupBy { if (filter.byUpload) it.uploadedDay else it.day }
    }
    val railDays =
        remember(model.dates, model.filter.ascending) {
            model.dates.filter { it.length == 10 }.distinct().sorted().let {
                if (model.filter.ascending) it else it.reversed()
            }
        }
    val columns = 2
    val gridPadding = 8.dp
    val gridGap = 8.dp
    val density = LocalDensity.current
    val monthCounts = remember(groups) { groups.keys.groupingBy { it.take(7) }.eachCount() }
    var railDay by remember { mutableStateOf<String?>(null) }
    var railHeld by remember { mutableStateOf(false) }
    var handledAnchor by rememberSaveable { mutableStateOf("") }
    val located = model.memories.firstOrNull { it.kind == "media" && it.id == filter.anchorMedia }
    LaunchedEffect(listDragged) { if (listDragged) railDay = null }
    val expandForSelection = selecting || filter.anchorMedia != null
    val preference = LocalContext.current.getSharedPreferences("timeline-view", 0)
    var folding by remember { mutableStateOf(preference.getBoolean("fold", false)) }
    var details by remember { mutableStateOf(preference.getBoolean("details", false)) }
    var unfolded by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    val stacks = remember(groups, folding, expandForSelection, filter.byUpload) {
        if (!folding || expandForSelection || filter.byUpload) emptyMap()
        else groups.values.filter { it.size > 8 }.flatten().filter { it.raw.text("capture_stack").isNotBlank() }
            .groupBy { it.raw.text("capture_stack") }.filterValues { it.size >= 3 }
    }
    val displayGroups = remember(groups, stacks, unfolded) {
        groups.mapValues { (_, rows) ->
            val seen = mutableSetOf<String>()
            rows.mapNotNull { row ->
                val key = row.raw.text("capture_stack")
                val series = stacks[key]
                if (series == null || key in unfolded) row
                else if (!seen.add(key)) null
                else series.firstOrNull { it.id == preference.getInt(model.api.scope + "|" + key, 0) } ?: row
            }
        }
    }
    val visibleGroups = remember(displayGroups, collapsedMonths, expandedDays, expandAllDays, expandForSelection) {
        displayGroups.filterKeys { expandForSelection || it.take(7) !in collapsedMonths }.mapValues { (day, rows) ->
            if (expandForSelection || (expandedDays[day] ?: expandAllDays)) rows else rows.take(8)
        }
    }
    val rowsByKey = remember(visibleGroups, columns) {
        visibleGroups.values.flatMap { it.chunked(columns) }.associateBy { "row-${it.first().key}" }
    }
    val rowIndices = remember(displayGroups, visibleGroups, columns, model.hasNewer, expandForSelection) {
        buildMap {
            put("timeline-summary", 0)
            var index = if (model.hasNewer) 2 else 1
            var previousMonth = ""
            displayGroups.forEach { (day, rows) ->
                val month = day.take(7)
                if (month != previousMonth) put("month-$month", index++)
                previousMonth = month
                val shown = visibleGroups[day] ?: return@forEach
                put("day-$day", index++)
                shown.chunked(columns).forEach { row ->
                    row.forEach { put("row-${it.key}", index) }
                    index++
                }
                if (rows.size > 8 && !expandForSelection) put("expand-$day", index++)
            }
        }
    }
    val dayIndices = remember(rowIndices) {
        rowIndices.filterKeys { it.startsWith("day-") }.mapKeys { it.key.removePrefix("day-") }
    }
    var readingPosition by remember(filter) { mutableStateOf<List<Pair<String, Int>>>(emptyList()) }
    val captureReadingPosition by rememberUpdatedState<(List<Memory>) -> Unit>({ updated ->
        if (railDay == null && !railHeld) {
            val anchorRows = listState.layoutInfo.visibleItemsInfo.filter {
                it.index >= listState.firstVisibleItemIndex && it.key != "timeline-newer"
            }.let { rows -> rows.filterNot { it.key == "timeline-summary" }.ifEmpty { rows } }
            val positions = anchorRows.flatMap { row ->
                val key = row.key as? String ?: return@flatMap emptyList()
                val cards = rowsByKey[key]
                if (cards == null) listOf(key to -row.offset)
                else cards.map { "row-${it.key}" to -row.offset }
            }
            // Prepending to the same day keeps its heading in place while moving its cards.
            val (cardPositions, headingPositions) = positions.partition { it.first.startsWith("row-") }
            readingPosition = cardPositions + headingPositions
            val newGroups = updated.groupBy { if (filter.byUpload) it.uploadedDay else it.day }
            val retainedCards = readingPosition.map { it.first }.toHashSet()
            for ((day, cards) in newGroups) {
                if (cards.size <= 8 || expandedDays[day] == true || day !in groups) continue
                if (cards.drop(8).any { "row-${it.key}" in retainedCards }) {
                    expandedDays = expandedDays + (day to true)
                }
            }
        }
    })
    val rememberReadingPosition: (List<Memory>) -> Unit = { captureReadingPosition(it) }
    fun loadPage(newer: Boolean) {
        model.load(more = true, newer = newer, showPageErrorInBanner = false, beforeItemsChanged = rememberReadingPosition)
    }
    LaunchedEffect(model.loading, rowIndices, readingPosition) {
        if (model.loading || readingPosition.isEmpty()) return@LaunchedEffect
        val position = readingPosition.firstNotNullOfOrNull { (key, offset) ->
            rowIndices[key]?.let { it to offset }
        }
        if (railDay == null && position != null) {
            val (index, offset) = position
            withFrameNanos {}
            val expectedKey = rowIndices.entries.firstOrNull { it.value == index }?.key
            val visible = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == expectedKey }
            if (visible == null) listState.scrollToItem(index, offset)
            else {
                val adjustment = visible.offset + offset
                if (adjustment != 0) listState.dispatchRawDelta(adjustment.toFloat())
            }
        }
        readingPosition = emptyList()
    }
    val readingDay by remember(dayIndices, railDays) {
        derivedStateOf {
            val reading = dayIndices.entries.lastOrNull { it.value <= listState.firstVisibleItemIndex }?.key
            reading ?: dayIndices.keys.firstOrNull() ?: railDays.firstOrNull().orEmpty()
        }
    }

    val refreshAllowed by rememberUpdatedState(!model.hasNewer && !model.loading && !railHeld && railDay == null)
    val refreshState = rememberPullToRefreshState(enabled = { refreshAllowed })
    LaunchedEffect(refreshState.isRefreshing) {
        if (refreshState.isRefreshing) {
            if (!model.hasNewer && !model.loading) {
                model.refresh(rememberReadingPosition)
                snapshotFlow { model.loading }.first { !it }
            }
            refreshState.endRefresh()
        }
    }

    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val nearNewer by remember(listState) {
        derivedStateOf {
            val info = listState.layoutInfo
            val viewportHeight = info.viewportEndOffset - info.viewportStartOffset
            val first = info.visibleItemsInfo.firstOrNull { it.index == listState.firstVisibleItemIndex }
            viewportHeight > 0 && first != null && first.index <= 3 &&
                listState.firstVisibleItemScrollOffset < viewportHeight / 2
        }
    }
    val newerError = model.pageErrors[TimelinePageEdge.START]
    val olderError = model.pageErrors[TimelinePageEdge.END]
    val showOlderStatus = model.nextCursor != null && (olderError != null || model.loadingPage == TimelinePageEdge.END)
    val lastContentIndex = remember(rowIndices) { rowIndices.values.maxOrNull() ?: 0 }
    val expectedItemCount = lastContentIndex + if (showOlderStatus) 2 else 1
    val nearOlder by remember(listState, lastContentIndex, expectedItemCount) {
        derivedStateOf {
            val info = listState.layoutInfo
            val lastVisibleIndex = info.visibleItemsInfo.lastOrNull()?.index
            // Ignore the previous layout while a different window of results is being composed.
            info.totalItemsCount == expectedItemCount && lastVisibleIndex != null && lastContentIndex - lastVisibleIndex <= 3
        }
    }
    val newestTarget = located?.key ?: filter.anchor
    val pagingBlocked = model.loading || railHeld || railDay != null || readingPosition.isNotEmpty() ||
        (filter.anchored && (newestTarget.isEmpty() || handledAnchor != newestTarget))
    val shouldLoadNewer = model.hasNewer && newerError == null && nearNewer
    val shouldLoadOlder = model.nextCursor != null && olderError == null && nearOlder
    LaunchedEffect(
        filter, model.nextCursor, model.previousCursor, pagingBlocked, shouldLoadNewer, shouldLoadOlder,
    ) {
        if (pagingBlocked) return@LaunchedEffect
        if (shouldLoadNewer) {
            loadPage(newer = true)
        } else if (shouldLoadOlder) {
            loadPage(newer = false)
        }
    }
    fun seek(day: String) {
        collapsedMonths = collapsedMonths - day.take(7)
        railDay = day
    }
    LaunchedEffect(railDay, railHeld, rowIndices, model.loading, listDragged) {
        val day = railDay ?: return@LaunchedEffect
        if (listDragged || model.loading) return@LaunchedEffect
        if (railHeld) delay(80)
        val index = located?.takeIf { it.day == day && !railHeld }?.let { rowIndices["row-${it.key}"] }
            ?: dayIndices[day]
        if (index != null) {
            listState.scrollToItem(index)
            if (!railHeld) railDay = null
        } else if (!railHeld) {
            if (model.filter.anchor != day) {
                model.applyFilter(model.filter.copy(anchor = day, anchorMedia = null))
            } else railDay = null
        }
    }
    LaunchedEffect(filter) {
        if (selectionQuery != filter.hashCode()) {
            selectionQuery = filter.hashCode()
            selected = emptySet()
            selecting = false
        }
        if (!filter.anchored) {
            railDay = null
            handledAnchor = ""
        }
    }
    LaunchedEffect(filter.anchor, located?.id, model.loading) {
        val day = located?.day ?: filter.anchor
        val anchorKey = located?.key ?: filter.anchor
        if (!model.loading && day.isNotEmpty() && handledAnchor != anchorKey) {
            handledAnchor = anchorKey
            if (located != null) {
                collapsedMonths = collapsedMonths - day.take(7)
                expandedDays = expandedDays + (day to true)
            }
            seek(day)
        }
    }
    val filterLabels = listOf(
        if (filter.people.size > 1) (if (filter.matchAll) "全部都有" else "任意一位") else "",
        filter.batch.takeIf(String::isNotEmpty)?.let { "批次 $it" }.orEmpty(),
        model.profiles.filter { it.id in filter.people }.joinToString("、") { it.label },
        model.uploaders.firstOrNull { it.optInt("id") == filter.uploader }?.text("username").orEmpty(),
        typeLabel(filter.type),
        filter.restriction?.label.orEmpty(),
        listOf(filter.start, filter.end).filter(String::isNotBlank).joinToString(" 至 "),
    ).filter(String::isNotBlank)
    val filterCount = listOf(
        filter.batch.isNotBlank(), filter.people.isNotEmpty(), filter.uploader != null,
        filter.type.isNotBlank(), filter.restriction != null, filter.start.isNotBlank() || filter.end.isNotBlank(),
    ).count { it }
    val compactYearControl = width < 360.dp && density.fontScale >= 1.3f
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            val toolbarSurface = MaterialTheme.colorScheme.surface.copy(alpha = .5f)
            val toolbarBorder = BorderStroke(1.dp, MaterialTheme.colorScheme.outline.copy(alpha = .3f))
            Box(Modifier.weight(1f)) {
                Surface(shape = CircleShape, color = toolbarSurface, border = toolbarBorder) {
                    TextButton({ yearMenu = true }, Modifier.heightIn(min = 48.dp),
                        contentPadding = PaddingValues(horizontal = if (compactYearControl) 6.dp else 10.dp)) {
                        Text(filter.year?.let { "${it}年" } ?: "全部年份", maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (!compactYearControl) Icon(Icons.Outlined.ExpandMore, null, Modifier.size(16.dp))
                    }
                }
                DropdownMenu(yearMenu, { yearMenu = false }) {
                    val years = (model.availableYears.orEmpty() + listOfNotNull(filter.year)).distinct().sortedDescending()
                    (listOf<Int?>(null) + years).forEach { year ->
                        DropdownMenuItem(
                            { Text(year?.let { "${it}年" } ?: "全部年份") },
                            {
                                yearMenu = false
                                model.applyFilter(filter.copy(year = year, anchor = "", anchorMedia = null))
                            },
                            leadingIcon = { if (year == filter.year) Icon(Icons.Outlined.Check, null) },
                        )
                    }
                    if (model.availableYears == null) DropdownMenuItem({ Text("读取年份") }, {
                        yearMenu = false
                        model.run { model.loadYears(refresh = true) }
                    })
                }
            }
            Surface(shape = CircleShape, color = toolbarSurface, contentColor = MaterialTheme.colorScheme.primary,
                border = toolbarBorder) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(horizontal = 2.dp)) {
                    if (account.canWrite) {
                        val changeSelection = { selecting = !selecting; selected = emptySet<Int>() }
                        if (density.fontScale < 1.4f) TextButton(changeSelection, Modifier.heightIn(min = 48.dp),
                            contentPadding = PaddingValues(horizontal = 8.dp)) { Text(if (selecting) "取消" else "选择") }
                        else IconButton(changeSelection) {
                            Icon(if (selecting) Icons.Outlined.Close else Icons.Outlined.CheckBox, if (selecting) "取消" else "选择")
                        }
                    }
                    IconButton({ navigate(Destination("search")) }) { Icon(Icons.Outlined.Search, "搜索照片和视频") }
                    IconButton({ filtering = true }, Modifier.semantics {
                        if (filterCount > 0) stateDescription = "${filterCount} 项已选"
                    }) {
                        Icon(if (filterCount == 0) Icons.Outlined.FilterList else Icons.Outlined.FilterAlt,
                            "筛选")
                    }
                    Box {
                        IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "更多时间线操作") }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem({ Text(if (folding) "取消连续快拍叠放" else "叠放连续快拍") }, {
                                folding = !folding; preference.edit().putBoolean("fold", folding).apply(); menu = false
                            }, enabled = !selecting && !filter.byUpload && !filter.anchored)
                            DropdownMenuItem({ Text(if (details) "隐藏上传人" else "显示上传人") }, {
                                details = !details; preference.edit().putBoolean("details", details).apply(); menu = false
                            })
                            DropdownMenuItem({ Text("我的收藏") }, { menu = false; navigate(Destination("favorites")) })
                            DropdownMenuItem({ Text("往年这周与家庭年册") }, { menu = false; navigate(Destination("recall")) })
                            DropdownMenuItem({ Text("按年龄看 · 同龄对比") }, { menu = false; navigate(Destination("ages")) })
                            DropdownMenuItem({ Text("照片地图") }, { menu = false; navigate(Destination("map")) })
                            DropdownMenuItem({ Text("排序") }, { menu = false; sorting = true })
                            HorizontalDivider()
                            DropdownMenuItem({ Text("刷新时间线") }, {
                                menu = false
                                model.refresh(rememberReadingPosition)
                            }, enabled = !model.loading)
                            DropdownMenuItem({ Text("批次查询") }, { menu = false; navigate(Destination("batches")) })
                            DropdownMenuItem({ Text("定位日期") }, { menu = false; locating = true })
                            if (account.canWrite) {
                                DropdownMenuItem({ Text("创建分享") }, { menu = false; navigate(Destination("shares", day = "create")) })
                                DropdownMenuItem({ Text("写日记") }, { menu = false; navigate(Destination("event-edit")) })
                                DropdownMenuItem({ Text("回收站") }, { menu = false; navigate(Destination("trash")) })
                            }
                            DropdownMenuItem({ Text("展开全部回忆") }, {
                                menu = false
                                railDay = null
                                collapsedMonths = emptySet()
                                expandAllDays = true
                                expandedDays = emptyMap()
                            }, enabled = !selecting)
                            DropdownMenuItem({ Text("收起全部回忆") }, {
                                menu = false
                                railDay = null
                                collapsedMonths = (railDays + groups.keys).map { it.take(7) }.toSet()
                                expandAllDays = false
                                expandedDays = emptyMap()
                            }, enabled = !selecting)
                        }
                    }
                    Box {
                        TimelineSortMenu(sorting, { sorting = false }, filter) {
                            model.applyFilter(it.copy(anchor = "", anchorMedia = null))
                        }
                    }
                }
            }
        }
        if (!selecting && !filter.anchored) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (filter.byUpload) "最近加入" else "回忆 · ${model.total}", Modifier.weight(1f))
                if (!filter.byUpload) TextButton({ model.applyFilter(TimelineFilter(byUpload = true)) }) { Text("最近加入") }
                TextButton({ navigate(Destination("inbox")) }) {
                    Icon(Icons.Outlined.Notifications, "家人新上传")
                    if (model.unread > 0) Text(if (model.unread > 99) "99+" else model.unread.toString())
                }
            }
        }
        if (filterLabels.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(filterLabels.joinToString(" · "), Modifier.weight(1f),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton({ model.applyFilter(TimelineFilter(
                    year = filter.year, byUpload = filter.byUpload, ascending = filter.ascending,
                )) }) { Text("清除") }
            }
        }
        if (filter.anchored) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("已定位到 ${located?.day ?: filter.anchor}", Modifier.weight(1f),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton({ model.applyFilter(filter.copy(anchor = "", anchorMedia = null)) }) { Text("回到起点") }
            }
        }
        if (model.loading && model.memories.isEmpty())
            LinearProgressIndicator(Modifier.fillMaxWidth())
        Row(Modifier.weight(1f).fillMaxWidth()) {
            if (railDays.size > 1)
                TimelineRail(railDays, railDay ?: readingDay, { railHeld = it }, ::seek)
            Box(Modifier.weight(1f).fillMaxHeight().clipToBounds().nestedScroll(refreshState.nestedScrollConnection)) {
                val selectableIds = remember(visibleGroups, account) {
                    visibleGroups.values.flatten().filter { it.kind == "media" && account.canEdit(it.raw) }.map { it.id }
                }
                val selectableSet = remember(selectableIds) { selectableIds.toHashSet() }
                val dragSelection = if (selecting) Modifier.timelineSwipeSelection(
                    state = listState,
                    locate = { point, width ->
                        val layout = listState.layoutInfo
                        val y = point.y + layout.viewportStartOffset
                        val row = layout.visibleItemsInfo.firstOrNull { y >= it.offset && y < it.offset + it.size }
                        val cards = rowsByKey[row?.key as? String]
                        val gap = with(density) { gridGap.roundToPx() }
                        val padding = with(density) { gridPadding.roundToPx() }
                        val cellWidth = (width - padding * 2 - gap * (columns - 1)).toFloat() / columns
                        val x = (if (rtl) width - point.x else point.x) - padding
                        if (x < 0 || cellWidth <= 0) null else {
                            val index = (x / (cellWidth + gap)).toInt()
                            cards?.getOrNull(index)?.takeIf {
                                it.kind == "media" && it.id in selectableSet && x - index * (cellWidth + gap) < cellWidth
                            }?.id
                        }
                    },
                    initial = { selected },
                    selectionAt = { initial, start, end -> timelineSwipeRange(initial, start, end, selectableIds) },
                    select = { selected = it },
                    showLimit = { model.error = "一次最多选择 200 项影像" },
                ) else Modifier
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize().then(dragSelection),
                    contentPadding =
                        PaddingValues(
                            horizontal = gridPadding,
                            vertical = 12.dp,
                        ),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    item("timeline-summary") {
                        if (!model.loading || groups.isNotEmpty()) {
                            Row(
                                Modifier.fillMaxWidth().padding(top = 4.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Text(if (filter.byUpload) "上传记录" else "回忆",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text("${model.total} 项", style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                    if (model.hasNewer)
                        item("timeline-newer") {
                            TimelinePageStatus(model.loadingPage == TimelinePageEdge.START, newerError, !model.loading) {
                                loadPage(newer = true)
                            }
                        }
                    var previousMonth = ""
                    groups.forEach { (day, memories) ->
                        val month = day.take(7)
                        if (month != previousMonth) {
                            item("month-$month") {
                                val collapsed = !expandForSelection && month in collapsedMonths
                                Column(Modifier.fillMaxWidth().semantics {
                                    heading()
                                    stateDescription = if (collapsed) "已收起" else "已展开"
                                }.clickable(enabled = !selecting) {
                                    collapsedMonths = if (collapsed) collapsedMonths - month else collapsedMonths + month
                                }) {
                                    Row(Modifier.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                                        Icon(if (collapsed) Icons.Outlined.ChevronRight else Icons.Outlined.ExpandMore,
                                            null, Modifier.size(17.dp), tint = MaterialTheme.colorScheme.primary)
                                        Spacer(Modifier.width(7.dp))
                                        Text(
                                            if (month.length == 7 && month[4] == '-') "${month.take(4)}年${month.takeLast(2).trimStart('0')}月"
                                            else "拍摄时间未知",
                                            Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                        Text("${monthCounts[month]} 天", style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                                }
                            }
                            previousMonth = month
                        }
                        val visible = visibleGroups[day]
                        if (visible != null) {
                            item("day-$day") {
                                Row(Modifier.heightIn(min = 38.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Box(Modifier.size(7.dp).background(MaterialTheme.colorScheme.primary, CircleShape))
                                    Spacer(Modifier.width(9.dp))
                                    Text(
                                        day.replace('-', '.'),
                                        fontWeight = FontWeight.SemiBold,
                                        fontFamily = FontFamily.Serif,
                                        modifier = Modifier.weight(1f).semantics { heading() },
                                    )
                                    Text(
                                        "${memories.size} 项",
                                        style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    if (account.canWrite && !model.filter.byUpload && day != "日期未知") {
                                        Box {
                                            IconButton({ dayMenu = day }) {
                                                Icon(Icons.Outlined.MoreHoriz, "$day 的操作", Modifier.size(21.dp)
                                                    .background(MaterialTheme.colorScheme.primary.copy(alpha = .08f), CircleShape).padding(2.dp),
                                                    tint = MaterialTheme.colorScheme.primary)
                                            }
                                            DropdownMenu(dayMenu == day, { dayMenu = null }) {
                                                DropdownMenuItem({ Text("上传到这一天") }, {
                                                    dayMenu = null
                                                    navigate(Destination("upload-day", day = day))
                                                })
                                                DropdownMenuItem(
                                                    { Text("文件夹管理") },
                                                    {
                                                        dayMenu = null
                                                        navigate(Destination("folder", day = day))
                                                    },
                                                )
                                                DropdownMenuItem(
                                                    { Text("写当天日记") },
                                                    {
                                                        dayMenu = null
                                                        navigate(Destination("event-edit", day = day))
                                                    },
                                                )
                                                DropdownMenuItem(
                                                    { Text("恢复默认顺序") },
                                                    {
                                                        dayMenu = null
                                                        model.run {
                                                            model.change(
                                                                "/media/reset-order",
                                                                "POST",
                                                                json("day" to day),
                                                            )
                                                        }
                                                    },
                                                )
                                                if (account.admin)
                                                    DropdownMenuItem(
                                                        {
                                                            Text(
                                                                if (model.sharing[day] == false)
                                                                    "设为家人可见并允许外链"
                                                                else "将当天设为仅管理员可见"
                                                            )
                                                        },
                                                        {
                                                            dayMenu = null
                                                            model.run {
                                                                model.change(
                                                                    "/timeline/days/$day/sharing",
                                                                    "PUT",
                                                                    json(
                                                                        "share_allowed" to
                                                                            (model.sharing[day] ==
                                                                                false)
                                                                    ),
                                                                )
                                                            }
                                                        },
                                                    )
                                            }
                                        }
                                    }
                                }
                            }
                            visible.chunked(columns).forEach { row ->
                                item("row-${row.first().key}") {
                                    Row(horizontalArrangement = Arrangement.spacedBy(gridGap)) {
                                        row.forEach { memory ->
                                            val canSelect = memory.kind == "media" && account.canEdit(memory.raw)
                                            Column(
                                                Modifier.weight(1f)
                                                    .clip(RoundedCornerShape(12.dp))
                                                    .combinedClickable(
                                                        enabled = !selecting || memory.kind == "media",
                                                        onClick = {
                                                            if (selecting && canSelect) {
                                                                if (memory.id in selected)
                                                                    selected = selected - memory.id
                                                                else if (selected.size < 200)
                                                                    selected = selected + memory.id
                                                                else model.error = "一次最多选择 200 项影像"
                                                            } else
                                                                navigate(
                                                                    Destination(
                                                                        when (memory.kind) {
                                                                            "event" -> "event"
                                                                            "folder" -> "folder"
                                                                            else -> "media"
                                                                        },
                                                                        memory,
                                                                        day = memory.day,
                                                                    )
                                                                )
                                                        },
                                                        onLongClick = {
                                                            if (canSelect) {
                                                                selecting = true
                                                                if (selected.size < 200)
                                                                    selected = selected + memory.id
                                                                else model.error = "一次最多选择 200 项影像"
                                                            }
                                                        },
                                                    )
                                            ) {
                                                TimelineCard(model.api, memory, memory.id in selected, filter.byUpload,
                                                    editLocked = account.canWrite && !account.canEdit(memory.raw), showUploader = details,
                                                    locateArchive = if (filter.byUpload && !selecting && memory.kind == "media")
                                                        ({ model.applyFilter(TimelineFilter(anchorMedia = memory.id)) }) else null)
                                                val key = memory.raw.text("capture_stack")
                                                stacks[key]?.let { stack ->
                                                    val open = key in unfolded
                                                    TextButton({
                                                        unfolded = if (open) unfolded - key else unfolded + key
                                                        expandedDays = expandedDays + (day to true)
                                                    }) { Text((if (open) "收起" else "叠放") + " ${stack.size} 张") }
                                                    if (open) TextButton({
                                                        preference.edit().putInt(model.api.scope + "|" + key, memory.id).apply()
                                                        unfolded = unfolded - key
                                                    }) { Text("设为封面") }
                                                }
                                            }
                                        }
                                        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                                    }
                                }
                            }
                            if (displayGroups.getValue(day).size > 8 && !expandForSelection)
                                item("expand-$day") {
                                    TextButton(
                                        {
                                            val wasExpanded = expandedDays[day] ?: expandAllDays
                                            expandedDays = expandedDays + (day to !wasExpanded)
                                            if (wasExpanded) seek(day)
                                        },
                                        Modifier.fillMaxWidth(),
                                    ) {
                                        Text(
                                            if (expandedDays[day] ?: expandAllDays) "收起当天影像"
                                            else "展开当天其余 ${displayGroups.getValue(day).size - 8} 项"
                                        )
                                    }
                                }
                        }
                    }
                    if (model.memories.isEmpty() && !model.loading && model.error.isBlank())
                        item {
                            if (filterCount > 0) EmptyState("没有符合条件的影像", "试试其他上传人、人物或日期范围。")
                            else EmptyState("还没有家庭回忆", "从上传页添加第一张照片或视频。")
                        }
                    if (showOlderStatus)
                        item("timeline-older") {
                            TimelinePageStatus(model.loadingPage == TimelinePageEdge.END, olderError, !model.loading) {
                                loadPage(newer = false)
                            }
                        }
                }
                PullToRefreshContainer(refreshState, Modifier.align(Alignment.TopCenter))
            }
        }
        if (selecting) {
            var selectionMenu by remember { mutableStateOf(false) }
            Surface(color = MaterialTheme.colorScheme.surface) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("已选 ${selected.size} / 200 项", style = MaterialTheme.typography.labelLarge)
                        Text("横向滑动多选", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Box {
                        TextButton({ selectionMenu = true }) { Text("更多操作") }
                        DropdownMenu(selectionMenu, { selectionMenu = false }) {
                            DropdownMenuItem({ Text("全选已加载") }, {
                                selected = model.memories.filter { it.kind == "media" && account.canEdit(it.raw) }
                                    .take(200).map { it.id }.toSet()
                                selectionMenu = false
                            })
                            DropdownMenuItem({ Text("批量整理") }, {
                                navigate(Destination("organize", ids = selected)); selectionMenu = false
                            }, enabled = selected.isNotEmpty())
                            DropdownMenuItem({ Text("用所选影像写日记") }, {
                                val day = model.memories.firstOrNull { it.kind == "media" && it.id in selected }?.day.orEmpty()
                                navigate(Destination("event-edit", ids = selected, day = day)); selectionMenu = false
                            }, enabled = selected.isNotEmpty())
                            DropdownMenuItem({ Text("移入回收站") }, {
                                deleteSelection = true; selectionMenu = false
                            }, enabled = selected.isNotEmpty())
                        }
                    }
                    Button({ navigate(Destination("shares", ids = selected)) },
                        enabled = selected.isNotEmpty() && model.memories.none { it.kind == "media" && it.id in selected && it.sharingLocked },
                        contentPadding = PaddingValues(horizontal = 12.dp), shape = MaterialTheme.shapes.small) { Text("分享所选") }
                }
            }
        }
    }
    if (filtering) FilterSheet(model, account.admin) { filtering = false }
    if (locating)
        MotionBottomSheet(onDismissRequest = { locating = false }) { dismissSheet ->
            Column(
                Modifier.padding(20.dp).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text("沿着日期找回忆", style = MaterialTheme.typography.titleLarge)
                if (railDays.isEmpty()) Text("当前范围内没有可定位的日期。")
                else {
                    var position by remember { mutableFloatStateOf(0f) }
                    val scale = remember(railDays) { TimelineScale(railDays) }
                    val selectedDay = scale.nearest(position.toDouble())
                    Text(selectedDay, style = MaterialTheme.typography.headlineSmall)
                    Slider(position, { position = it }, valueRange = 0f..1f)
                    Button(
                        {
                            seek(selectedDay)
                            dismissSheet {}
                        },
                        Modifier.fillMaxWidth(),
                    ) {
                        Text("前往这一天")
                    }
                    model.dates
                        .groupBy { it.take(7) }
                        .forEach { (month, days) ->
                            Text(month, fontWeight = FontWeight.SemiBold)
                            days.forEach { day ->
                                TextButton({
                                    seek(day)
                                    dismissSheet {}
                                }) {
                                    Text(day)
                                }
                            }
                        }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
    if (deleteSelection)
        ConfirmDialog(
            "移入回收站",
            "将已选 ${selected.size} 项影像移入回收站，可在回收站恢复。",
            "移入回收站",
            { deleteSelection = false },
        ) {
            deleteSelection = false
            model.run {
                selected.forEach { model.api.write("/media/$it", "DELETE") }
                selected = emptySet()
                model.load()
            }
        }
}

@Composable
private fun TimelinePageStatus(loading: Boolean, error: String?, canRetry: Boolean, retry: () -> Unit) {
    when {
        loading -> Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        }
        error != null -> Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(error, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error,
                textAlign = TextAlign.Center)
            TextButton(retry, enabled = canRetry) { Text("重试加载回忆") }
        }
    }
}

@Composable
internal fun TimelineCard(
    api: YearlyApi, memory: Memory, selected: Boolean, byUpload: Boolean,
    details: Boolean = true, editLocked: Boolean = false, showUploader: Boolean = false,
    locateArchive: (() -> Unit)? = null,
) {
    val colors = MaterialTheme.colorScheme
    val typography = MaterialTheme.typography
    val live = memory.type == "live_photo"
    val video = memory.type == "video"
    val title = memory.title.trim()
    val showMediaCaption = memory.kind == "media" && details
    val coverRatio = if (showMediaCaption) 1f else 4f / 3f
    val cornerInset = if (showMediaCaption) 5.dp else 7.dp
    val statusSize = if (showMediaCaption) 18.dp else 25.dp
    val statusPadding = if (showMediaCaption) 3.dp else 5.dp
    val statusBackground = colors.surface.copy(alpha = if (showMediaCaption) .92f else .90f)
    Box(Modifier.fillMaxWidth().aspectRatio(coverRatio).clip(RoundedCornerShape(14.dp))) {
        if (memory.kind == "event") {
            Column(
                Modifier.fillMaxSize().background(colors.primary.copy(alpha = .07f)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Text("成长日记", color = colors.primary, style = typography.labelSmall)
                Text(memory.label, style = typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(memory.raw.text("content"), color = colors.onSurfaceVariant, style = typography.bodySmall,
                    maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
        } else {
            PreviewImage(api, memory, Modifier.matchParentSize(), showBadge = false, contentScale = ContentScale.Fit,
                backdrop = thumbnailBackdrop())
            if (!showMediaCaption && (title.isNotEmpty() || video)) {
                val titleGradient = Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = .7f)))
                Row(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().then(
                        if (title.isNotEmpty()) Modifier.background(titleGradient).padding(top = 24.dp) else Modifier
                    ).padding(start = if (live) 62.dp else 10.dp, end = 10.dp, bottom = if (video) 7.dp else 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(title, Modifier.weight(1f), color = Color.White, style = typography.labelMedium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (video) VideoDurationBadge(memory.videoDuration)
                }
            }
            if (video && showMediaCaption) {
                VideoDurationBadge(memory.videoDuration, Modifier.align(Alignment.BottomEnd).padding(cornerInset), compact = true)
            }
            if (live) {
                LivePhotoBadge(Modifier.align(Alignment.BottomStart).padding(cornerInset), compact = showMediaCaption)
            }
            if (editLocked) Icon(Icons.Outlined.Lock, "已锁定编辑",
                Modifier.align(Alignment.TopStart).padding(cornerInset).size(statusSize)
                    .background(statusBackground, CircleShape).padding(statusPadding), tint = colors.onSurface)
            if (selected || memory.sharingLocked) {
                Column(Modifier.align(Alignment.TopEnd).padding(cornerInset),
                    horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    if (memory.sharingLocked) Icon(
                        if (memory.adminOnly) Icons.Outlined.AdminPanelSettings else Icons.Outlined.LinkOff,
                        if (memory.adminOnly) "仅管理员可见" else "禁止外链分享",
                        Modifier.size(statusSize).background(statusBackground, CircleShape).padding(statusPadding),
                        tint = colors.onSurface)
                    if (selected) Icon(Icons.Outlined.CheckCircle, "已选择",
                        Modifier.size(if (showMediaCaption) 22.dp else 28.dp)
                            .background(colors.surface, CircleShape).padding(3.dp), tint = colors.primary)
                }
            }
        }
    }
    if (showMediaCaption) {
        Column(Modifier.padding(top = 5.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (title.isNotEmpty()) {
                Text(title, color = colors.onSurface, style = typography.labelMedium,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            memory.children.filter { it.type == "child" }.forEach { child ->
                val age = child.raw.text("age")
                if (age.isNotEmpty()) Text(age, style = typography.bodySmall, color = colors.onSurfaceVariant)
            }
            if (byUpload || showUploader) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Outlined.AccountCircle, null, Modifier.size(13.dp), tint = colors.onSurfaceVariant)
                Text(memory.uploader,
                    style = typography.labelSmall, color = colors.onSurfaceVariant,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (byUpload && locateArchive != null) {
                memory.uploadedAt?.let {
                    Text("上传于 ${it.toLocalTime().format(java.time.format.DateTimeFormatter.ofPattern("HH:mm"))}",
                        style = typography.labelSmall, color = colors.onSurfaceVariant)
                }
                TextButton(locateArchive, contentPadding = PaddingValues(horizontal = 3.dp)) {
                    Text("跳到归档 · ${memory.day}", style = typography.labelSmall)
                }
            }
        }
    }
}

@Composable
private fun VideoDurationBadge(duration: String?, modifier: Modifier = Modifier, compact: Boolean = false) {
    val textStyle = MaterialTheme.typography.labelSmall
    Row(modifier.background(Color.Black.copy(alpha = if (compact) .84f else .75f), CircleShape)
        .padding(horizontal = if (compact) 4.dp else 7.dp, vertical = if (compact) 1.dp else 4.dp),
        horizontalArrangement = Arrangement.spacedBy(if (compact) 2.dp else 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.PlayArrow, "视频", Modifier.size(if (compact) 10.dp else 13.dp), tint = Color.White)
        duration?.let { Text(it, color = Color.White, style = if (compact) textStyle.copy(fontSize = 10.sp, lineHeight = 12.sp) else textStyle,
            maxLines = 1) }
    }
}

@Composable
private fun LivePhotoBadge(modifier: Modifier, compact: Boolean = false) {
    val colors = MaterialTheme.colorScheme
    val textStyle = MaterialTheme.typography.labelSmall
    val background = if (compact) Color.Black.copy(alpha = .84f) else colors.surface.copy(alpha = .90f)
    val foreground = if (compact) Color.White else colors.onSurface
    Row(modifier.background(background, CircleShape)
        .padding(horizontal = if (compact) 4.dp else 5.dp, vertical = if (compact) 1.dp else 3.dp),
        horizontalArrangement = Arrangement.spacedBy(if (compact) 2.dp else 3.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.MotionPhotosOn, null, Modifier.size(if (compact) 10.dp else 12.dp), tint = foreground)
        Text("LIVE", style = if (compact) textStyle.copy(fontSize = 10.sp, lineHeight = 12.sp) else textStyle,
            color = foreground, maxLines = 1)
    }
}

@Composable
internal fun thumbnailBackdrop() = if (MaterialTheme.colorScheme.background.luminance() < .2f)
    Color(0xFF1C1C1E) else Color(0xFFF2F2F7)

@Composable
private fun TimelineSortMenu(
    open: Boolean,
    close: () -> Unit,
    filter: TimelineFilter,
    sort: (TimelineFilter) -> Unit,
) {
    DropdownMenu(open, close) {
        DropdownMenuItem({ Text("按归档日期") }, { close(); sort(filter.copy(byUpload = false)) },
            leadingIcon = { if (!filter.byUpload) Icon(Icons.Outlined.Check, null) })
        DropdownMenuItem({ Text("按上传时间") }, { close(); sort(filter.copy(byUpload = true)) },
            leadingIcon = { if (filter.byUpload) Icon(Icons.Outlined.Check, null) })
        HorizontalDivider()
        DropdownMenuItem({ Text("从新到旧") }, { close(); sort(filter.copy(ascending = false)) },
            leadingIcon = { if (!filter.ascending) Icon(Icons.Outlined.Check, null) })
        DropdownMenuItem({ Text("从旧到新") }, { close(); sort(filter.copy(ascending = true)) },
            leadingIcon = { if (filter.ascending) Icon(Icons.Outlined.Check, null) })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilterSheet(
    model: AppModel,
    isAdmin: Boolean,
    initial: TimelineFilter = model.filter,
    map: Boolean = false,
    search: Boolean = false,
    apply: (TimelineFilter) -> Unit = model::applyFilter,
    close: () -> Unit,
) {
    var filter by remember { mutableStateOf(initial.copy(anchor = "", anchorMedia = null)) }
    var error by remember { mutableStateOf("") }
    var pickingBatch by remember { mutableStateOf(false) }
    var dateRange by remember { mutableStateOf(filter.start.isNotEmpty() || filter.end.isNotEmpty()) }
    val account by model.api.account.collectAsStateWithLifecycle()
    MotionBottomSheet(onDismissRequest = close) { dismissSheet ->
        Column(Modifier.fillMaxWidth().fillMaxHeight(.85f).padding(horizontal = 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(if (pickingBatch) "上传批次" else "筛选影像", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                TextButton({ if (pickingBatch) pickingBatch = false else dismissSheet {} }) {
                    Text(if (pickingBatch) "返回" else "取消")
                }
            }
            if (pickingBatch) {
                TextButton({
                    filter = filter.copy(batch = "")
                    pickingBatch = false
                }) { Text("全部批次") }
                BatchesContent(model) {
                    filter = filter.copy(batch = it)
                    pickingBatch = false
                }
                return@Column
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Surface(shape = MaterialTheme.shapes.medium) {
                    Column(Modifier.padding(12.dp)) {
                        account?.familyProfileId?.let { me ->
                            TextButton({
                                filter = if (me in filter.people) filter.copy(people = filter.people - me)
                                         else filter.copy(people = filter.people + me, matchAll = true)
                            }) { Text(if (me in filter.people) "移除我" else "有我一起") }
                        }
                        if (filter.people.size > 1) Choice("档案匹配方式", if (filter.matchAll) "all" else "any",
                            listOf("any" to "任意一位", "all" to "全部都有")) { filter = filter.copy(matchAll = it == "all") }
                        PeoplePicker(model, filter.people, currentProfileId = account?.familyProfileId) {
                            filter = filter.copy(people = it)
                        }
                    }
                }
                SettingsGroup("影像") {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        val types = listOf("" to "全部", "photo" to "照片", "live_photo" to "实况", "video" to "视频")
                        if (LocalDensity.current.fontScale >= 1.4f) {
                            Choice("影像类型", filter.type, types) { filter = filter.copy(type = it) }
                        } else Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            types.forEach { (type, label) ->
                                FilterChip(filter.type == type, { filter = filter.copy(type = type) },
                                    label = { Text(label, maxLines = 1) }, modifier = Modifier.weight(1f))
                            }
                        }
                        run {
                            val restrictions = MediaRestriction.entries.filter { isAdmin || it != MediaRestriction.ADMIN_ONLY }
                            Choice("权限范围", filter.restriction?.parameter.orEmpty(),
                                listOf("" to "不限") + restrictions.map { it.parameter to it.label }) { value ->
                                filter = filter.copy(restriction = restrictions.find { it.parameter == value })
                            }
                        }
                        if (!map) {
                            SettingsAction("上传批次", filter.batch.ifBlank { "全部" }, Icons.Outlined.Layers) {
                                pickingBatch = true
                            }
                        }
                        Choice("上传人", filter.uploader?.toString().orEmpty(),
                            listOf("" to "全部上传人") + model.uploaders.map {
                                val id = it.getInt("id")
                                val name = it.text("nickname").ifBlank { it.text("username") }
                                id.toString() to (name + if (id == account?.id) "（我）" else "")
                            }) {
                            filter = filter.copy(uploader = it.toIntOrNull())
                        }
                    }
                }
                SettingsGroup(if (filter.byUpload) "上传日期范围" else "归档日期范围") {
                    ToggleRow("指定日期范围", dateRange) {
                        dateRange = it
                        error = ""
                        if (it && filter.start.isBlank() && filter.end.isBlank()) {
                            val today = java.time.LocalDate.now()
                            filter = filter.copy(start = today.minusMonths(1).toString(), end = today.toString())
                        }
                    }
                    if (dateRange) {
                        DateField("开始日期", filter.start) { filter = filter.copy(start = it); error = "" }
                        DateField("结束日期", filter.end) { filter = filter.copy(end = it); error = "" }
                    }
                }
            }
            if (error.isNotBlank()) Text(error, color = MaterialTheme.colorScheme.error)
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton({
                    filter = TimelineFilter(year = if (search) null else filter.year, byUpload = filter.byUpload, ascending = filter.ascending)
                    dateRange = false
                    error = ""
                },
                    Modifier.weight(1f).heightIn(min = 48.dp)) { Text("重置") }
                Button({
                    if (dateRange && filter.start.isNotBlank() && filter.end.isNotBlank() && filter.start > filter.end)
                        error = "结束日期不能早于开始日期"
                    else {
                        apply(if (dateRange) filter else filter.copy(start = "", end = ""))
                        dismissSheet {}
                    }
                }, Modifier.weight(1.5f).heightIn(min = 48.dp), shape = MaterialTheme.shapes.small) { Text("应用筛选") }
            }
        }
    }
}

fun typeLabel(type: String) =
    when (type) {
        "photo" -> "照片"
        "video" -> "视频"
        "live_photo" -> "动态照片"
        else -> ""
    }

@Composable
fun EmptyState(title: String, detail: String = "") {
    Column(
        Modifier.fillMaxWidth().padding(vertical = 40.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(
            Icons.Outlined.PhotoAlbum,
            null,
            Modifier.size(40.dp),
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        if (detail.isNotBlank())
            Text(
                detail,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodyMedium,
                textAlign = TextAlign.Center,
            )
    }
}
