package family.yearly.app

import kotlinx.coroutines.launch
import androidx.compose.foundation.gestures.stopScroll
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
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
    fileId: Int? = memory.primary?.id,
    showRetry: Boolean = true,
) {
    var retry by remember(memory.key) { mutableIntStateOf(0) }
    val resource by rememberPreviewResource(api, memory.id, fileId, purpose, retry)
    var imageFailed by remember(memory.key, retry) { mutableStateOf(false) }
    Box(
        modifier.background(backdrop),
        contentAlignment = Alignment.Center,
    ) {
        val url = resource?.url
        if (url != null && !imageFailed) {
            AsyncImage(
                rememberPreviewImageRequest(api, memory.id, fileId, url, purpose),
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
                if (resource != null && showRetry)
                    TextButton({ retry++ }) {
                        Text("重试预览", style = MaterialTheme.typography.labelSmall)
                    }
                else if (resource == null) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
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
    val scope = rememberCoroutineScope()
    val accessibility = LocalAccessibilityManager.current
    val rail = remember(model.api.scope, filter.copy(anchor = ""), accessibility) {
        TimelineRailState(scope, timeout = { duration ->
            accessibility?.calculateRecommendedTimeoutMillis(
                duration, containsIcons = true, containsText = true, containsControls = true,
            ) ?: duration
        })
    }
    DisposableEffect(rail) { onDispose { rail.hide(reset = true) } }
    val groups = remember(model.memories, filter.byUpload) {
        model.memories.groupBy { if (filter.byUpload) it.uploadedDay else it.day }
    }
    val railDays = remember(model.dates, groups.keys, filter.ascending) {
        TimelineScale.orderedDays(model.dates, groups.keys, filter.ascending)
    }
    val density = LocalDensity.current
    val columns = if (density.fontScale >= 1.65f) 2 else 3
    val gridPadding = 5.dp
    val gridGap = 3.dp
    val dayLimit = columns * 3
    val monthCounts = remember(groups) { groups.keys.groupingBy { it.take(7) }.eachCount() }
    var railDay by remember(rail) { mutableStateOf<String?>(null) }
    var seekingYearStart by remember(rail) { mutableStateOf(false) }
    val railHeld = rail.held
    LaunchedEffect(listState, railHeld) {
        if (railHeld && listState.isScrollInProgress) listState.stopScroll()
    }
    val canScrub = !selecting && filter.anchorMedia == null && railDays.size > 1
    val railScroll = remember(rail, density) { rail.observeScroll(density.density) }
    LaunchedEffect(selecting, canScrub) {
        if (selecting || filter.anchorMedia != null) rail.hide(reset = true)
    }
    var handledAnchor by rememberSaveable { mutableStateOf("") }
    val located = model.memories.firstOrNull { it.kind == "media" && it.id == filter.anchorMedia }
    val jumpOrigin = model.dateJumpOrigin
    fun cancelDateJump() {
        val original = jumpOrigin ?: return
        handledAnchor = original.anchor
        railDay = null
        rail.previous = null
        rail.restoring = null
        model.cancelDateJump()
    }
    LaunchedEffect(listDragged, selecting) {
        if (listDragged || selecting) {
            cancelDateJump()
            railDay = null
        }
    }
    val expandForSelection = selecting || filter.anchorMedia != null
    val preference = LocalContext.current.getSharedPreferences("timeline-view", 0)
    var folding by remember { mutableStateOf(preference.getBoolean("fold", false)) }
    var details by remember { mutableStateOf(preference.getBoolean("details", false)) }
    var railRight by remember { mutableStateOf(preference.getBoolean("railRight", true)) }
    var showMonths by remember { mutableStateOf(preference.getBoolean("months", false)) }
    var showAges by remember { mutableStateOf(preference.getBoolean("ages", false)) }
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
    val visibleGroups = remember(displayGroups, collapsedMonths, expandedDays, expandAllDays, expandForSelection, showMonths, dayLimit) {
        displayGroups.filterKeys { expandForSelection || !showMonths || it.take(7) !in collapsedMonths }.mapValues { (day, rows) ->
            if (expandForSelection || (expandedDays[day] ?: expandAllDays)) rows else rows.take(dayLimit)
        }
    }
    val rowsByKey = remember(visibleGroups, columns) {
        visibleGroups.values.flatMap { it.chunked(columns) }.associateBy { "row-${it.first().key}" }
    }
    val rowIndices = remember(displayGroups, visibleGroups, columns, model.hasNewer, expandForSelection, showMonths) {
        buildMap {
            var index = if (model.hasNewer) 1 else 0
            var previousMonth = ""
            displayGroups.forEach { (day, rows) ->
                val month = day.take(7)
                if (showMonths && month != previousMonth) put("month-$month", index++)
                previousMonth = month
                val shown = visibleGroups[day] ?: return@forEach
                put("day-$day", index++)
                shown.chunked(columns).forEach { row ->
                    row.forEach { put("row-${it.key}", index) }
                    index++
                }
                if (rows.size > dayLimit && !expandForSelection) put("expand-$day", index++)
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
            }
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
                if (cards.size <= dayLimit || expandedDays[day] == true || day !in groups) continue
                if (cards.drop(dayLimit).any { "row-${it.key}" in retainedCards }) {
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
    var syncedNotice by rememberSaveable(model.api.scope) { mutableIntStateOf(model.latestNotice) }
    val atTop by remember(listState) {
        derivedStateOf { !listState.canScrollBackward && !listState.isScrollInProgress }
    }
    LaunchedEffect(model.latestNotice, atTop, model.loading, selecting, filter.anchored) {
        // A family upload should appear when returning to the top, without moving someone reading older photos.
        if (atTop && !model.loading && !selecting && !filter.anchored && model.latestNotice > syncedNotice) {
            val refresh = syncedNotice != 0 || model.unread != 0
            syncedNotice = model.latestNotice
            if (refresh) model.refresh()
        }
    }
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
    fun yearTarget(day: String) = TimelineScale.yearTarget(railDays, day) { candidate ->
        groups[candidate]?.all { it.kind == "event" } == true
    }
    fun seek(day: String, restore: RailLocation? = null, yearStart: Boolean = false) {
        seekingYearStart = yearStart
        rail.restoring = restore
        collapsedMonths = collapsedMonths - day.take(7)
        railDay = day
    }
    fun jumpFromRail(requested: String, yearStart: Boolean) {
        val day = if (yearStart && model.hasLoadedTimeline) yearTarget(requested) else requested
        val position = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == listState.firstVisibleItemIndex }
        if (position != null && readingDay in railDays && (day != readingDay || position.key != "day-$day" || position.offset != 0)) {
            rail.previous = RailLocation(readingDay, position.key.toString(), -position.offset)
        }
        seek(day, yearStart = yearStart)
    }
    fun returnToStart() {
        rail.hide(reset = true)
        railDay = null
        if (filter.anchored) model.applyFilter(filter.copy(anchor = "", anchorMedia = null))
        else scope.launch { listState.scrollToItem(0) }
    }
    LaunchedEffect(railDay, seekingYearStart, railHeld, rowIndices, model.loading, model.hasLoadedTimeline, listDragged) {
        val day = railDay ?: return@LaunchedEffect
        if (listDragged || model.loading || railHeld) return@LaunchedEffect
        if (!model.hasLoadedTimeline && filter.anchor == day) return@LaunchedEffect
        if (seekingYearStart && model.hasLoadedTimeline) {
            val target = yearTarget(day)
            if (target != day) {
                seek(target, yearStart = true)
                return@LaunchedEffect
            }
        }
        val restore = rail.restoring?.takeIf { it.day == day }
        val restoredRow = restore?.let { rowIndices[it.row] }
        val index = restoredRow ?: located?.takeIf { it.day == day }?.let { rowIndices["row-${it.key}"] }
            ?: dayIndices[day]
        if (model.hasLoadedTimeline && index != null) {
            listState.scrollToItem(index, if (restoredRow != null) restore.offset else 0)
        } else if (filter.anchor != day) {
            handledAnchor = day
            model.applyFilter(filter.copy(anchor = day, anchorMedia = null))
            return@LaunchedEffect
        }
        // On success, including an empty day, resume paging and allow returning to the previous photo.
        rail.restoring = null
        railDay = null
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
        filter.year?.let { "${it}年" }.orEmpty(),
        if (filter.people.size > 1) (if (filter.matchAll) "全部都有" else "任意一位") else "",
        filter.batch.takeIf(String::isNotEmpty)?.let { "批次 $it" }.orEmpty(),
        if (filter.people.isEmpty()) "" else model.profiles.filter { it.id in filter.people }
            .joinToString("、") { it.label }.ifEmpty { "已选人物与宠物" },
        filter.uploader?.let { id ->
            model.uploaders.firstOrNull { it.optInt("id") == id }?.let { it.text("nickname").ifBlank { it.text("username") } } ?: "已选上传人"
        }.orEmpty(),
        typeLabel(filter.type),
        filter.restriction?.label.orEmpty(),
        listOf(filter.start, filter.end).filter(String::isNotBlank).joinToString(" 至 "),
    ).filter(String::isNotBlank)
    val filterCount = filter.filterCount
    val inlineTools = width >= (if (account.admin) 385.dp else 330.dp) && density.fontScale <= 1.25f
    val changeSelection = { selecting = !selecting; selected = emptySet<Int>() }
    Column(Modifier.fillMaxSize()) {
        val tools: @Composable RowScope.() -> Unit = {
            if (account.admin) TextButton({ navigate(Destination("assistant")) },
                Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp), contentPadding = PaddingValues(horizontal = 8.dp)) { Text("整理") }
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
                    DropdownMenuItem({ Text(if (details) "隐藏标题和上传人" else "显示标题和上传人") }, {
                        details = !details; preference.edit().putBoolean("details", details).apply(); menu = false
                    })

                    DropdownMenuItem({ Text(if (showAges) "隐藏逐张年龄" else "逐张显示年龄") }, {
                        showAges = !showAges; preference.edit().putBoolean("ages", showAges).apply(); menu = false
                    })
                    if (canScrub) {
                        DropdownMenuItem({ Text(if (rail.visible) "收起日期轴" else "显示日期轴") }, {
                            rail.toggle(); menu = false
                        })
                        DropdownMenuItem({ Text(if (railRight) "日期轴移到左侧" else "日期轴移到右侧") }, {
                            railRight = !railRight
                            preference.edit().putBoolean("railRight", railRight).apply()
                            if (!rail.visible) rail.toggle()
                            menu = false
                        })
                        DropdownMenuItem({ Text(if (filter.ascending) "回到最早" else "回到最新") }, {
                            returnToStart(); menu = false
                        })
                    }
                    DropdownMenuItem({ Text(if (showMonths) "隐藏月份分组" else "按月分组") }, {
                        showMonths = !showMonths; preference.edit().putBoolean("months", showMonths).apply(); menu = false
                    })
                    DropdownMenuItem({ Text("往年这周与家庭年册") }, { menu = false; navigate(Destination("recall")) })
                    DropdownMenuItem({ Text("按年龄看 · 同龄对比") }, { menu = false; navigate(Destination("ages")) })

                    DropdownMenuItem({ Text("排序") }, { menu = false; sorting = true })
                    HorizontalDivider()
                    DropdownMenuItem({ Text("刷新时间线") }, {
                        menu = false
                        model.refresh(rememberReadingPosition)
                    }, enabled = !model.loading)
                    DropdownMenuItem({ Text("批次查询") }, { menu = false; navigate(Destination("batches")) })
                    DropdownMenuItem({ Text("定位日期") }, { menu = false; locating = true })
                    if (account.canWrite) {
                        DropdownMenuItem({ Text("创建分享") }, {
                            menu = false
                            navigate(Destination("shares", day = "create", shareInput = filter.shareInput(selected.isNotEmpty())))
                        })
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
                        showMonths = true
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
        Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 6.dp, top = 6.dp).heightIn(min = 56.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text(if (selecting) "已选 ${selected.size} 项" else "相册", style = if (selecting)
                MaterialTheme.typography.headlineSmall else MaterialTheme.typography.headlineLarge,
                fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
            if (selecting) {
                Spacer(Modifier.weight(1f))
                TextButton(changeSelection) { Text("取消") }
            } else {
                Box(Modifier.weight(1f)) {
                    TextButton({ yearMenu = true }, contentPadding = PaddingValues(horizontal = 8.dp)) {
                        Text(filter.year?.let { "${it} 年" } ?: "全部年份", maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Icon(Icons.Outlined.ExpandMore, null, Modifier.size(16.dp))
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
                if (inlineTools) tools()
            }
        }
        if (!selecting) {
            if (!inlineTools) Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp), content = tools)
            Row(Modifier.fillMaxWidth().padding(start = 8.dp, end = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically) {
                    AlbumShortcut(if (filter.byUpload) "上传顺序" else "时间线", active = true,
                        railOpen = if (canScrub && !filter.byUpload) rail.visible else null) {
                        if (filter.byUpload) model.applyFilter(filter.copy(byUpload = false, anchor = "", anchorMedia = null))
                        else if (canScrub) rail.toggle()
                        else returnToStart()
                    }
                    AlbumShortcut("最近加入") { navigate(Destination("recent")) }
                    AlbumShortcut("收藏") { navigate(Destination("favorites")) }
                    AlbumShortcut("地图") { navigate(Destination("map")) }
                }
                if (account.canWrite) TextButton(changeSelection, contentPadding = PaddingValues(horizontal = 8.dp)) { Text("选择") }
            }
        }
        if (!selecting && filterCount > 0) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(filterLabels.joinToString(" · "),
                    Modifier.weight(1f).horizontalScroll(rememberScrollState()), maxLines = 1,
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                FilledTonalButton({ model.applyFilter(filter.cleared()) },
                    Modifier.heightIn(min = 48.dp), contentPadding = PaddingValues(horizontal = 12.dp),
                    shape = MaterialTheme.shapes.small) {
                    Icon(Icons.Outlined.Cancel, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("清空筛选")
                }
            }
        }
        val displayed = jumpOrigin ?: filter
        if (displayed.anchored) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                val target = located?.day ?: displayed.anchor
                val failed = jumpOrigin == null && !model.hasLoadedTimeline && !model.loading
                val status = when {
                    failed -> "未能定位到 $target"
                    jumpOrigin == null && !model.hasLoadedTimeline -> "正在定位 $target"
                    filter.anchor.isNotEmpty() && target !in groups -> "$target 当天暂无影像"
                    else -> "已定位到 $target"
                }
                Text(status, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (failed) TextButton({
                    if (filter.anchor.isNotEmpty()) seek(filter.anchor, rail.restoring, seekingYearStart)
                    model.load()
                }) { Text("重新加载") }
                TextButton(::returnToStart) { Text("回到起点") }
            }
        }
        if (model.loading && model.memories.isEmpty())
            LinearProgressIndicator(Modifier.fillMaxWidth())
        Box(Modifier.weight(1f).fillMaxWidth()) {
            Box(Modifier.fillMaxSize().clipToBounds().nestedScroll(refreshState.nestedScrollConnection)
                .then(if (canScrub) Modifier.nestedScroll(railScroll) else Modifier)) {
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
                            vertical = 4.dp,
                        ),
                    verticalArrangement = Arrangement.spacedBy(gridGap),
                ) {
                    if (model.hasNewer)
                        item("timeline-newer") {
                            TimelinePageStatus(model.loadingPage == TimelinePageEdge.START, newerError, !model.loading) {
                                loadPage(newer = true)
                            }
                        }
                    var previousMonth = ""
                    groups.forEach { (day, memories) ->
                        val month = day.take(7)
                        if (showMonths && month != previousMonth) {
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
                                Row(Modifier.fillMaxWidth().padding(start = if (rail.visible && !railRight) TimelineRailWidth + 6.dp else 13.dp,
                                    end = if (rail.visible && railRight) TimelineRailWidth else 0.dp,
                                    top = 5.dp).heightIn(min = 44.dp),
                                    verticalAlignment = Alignment.CenterVertically) {
                                    AlbumDate(day, memories, model.splitDayAges[day], Modifier.weight(1f), includeYear = filter.year == null)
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
                                        row.forEachIndexed { column, memory ->
                                            val canSelect = memory.kind == "media" && account.canEdit(memory.raw)
                                            Column(
                                                Modifier.weight(1f)
                                                    .clip(RoundedCornerShape(4.dp))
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
                                                    details = details, showAges = showAges, selecting = selecting && canSelect,
                                                    badgeEndInset = if (canScrub && rail.visible && railRight && column == columns - 1)
                                                        TimelineRailWidth - gridPadding else 0.dp,
                                                    editLocked = account.canWrite && !account.canEdit(memory.raw), showUploader = details,
                                                    locateArchive = if (filter.byUpload && !selecting && memory.kind == "media")
                                                        ({ navigate(Destination("archive", item = memory)) }) else null)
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
                            if (displayGroups.getValue(day).size > dayLimit && !expandForSelection)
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
                                            else "展开当天其余 ${displayGroups.getValue(day).size - dayLimit} 项"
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
            if (canScrub && rail.visible) {
                TimelineRail(rail, railDays, railDay ?: readingDay, railRight, ::jumpFromRail)
            }
            var waitingForJump by remember(jumpOrigin, filter.anchor) { mutableStateOf(false) }
            LaunchedEffect(jumpOrigin, filter.anchor) {
                if (jumpOrigin != null) {
                    delay(220)
                    waitingForJump = true
                }
            }
            if (jumpOrigin != null && (waitingForJump || model.dateJumpError != null)) {
                Surface(
                    Modifier.align(Alignment.BottomCenter).padding(10.dp),
                    shape = RoundedCornerShape(16.dp), shadowElevation = 6.dp,
                ) {
                    Column(Modifier.padding(horizontal = 14.dp, vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        val failure = model.dateJumpError
                        if (failure != null) {
                            Text("未能定位到 ${filter.anchor}", style = MaterialTheme.typography.titleSmall)
                            Text(failure, style = MaterialTheme.typography.bodySmall)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (failure == null) {
                                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                                Text("正在定位 ${filter.anchor}", Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyMedium)
                            } else TextButton({
                                seek(filter.anchor, rail.restoring, seekingYearStart)
                                model.load()
                            }) { Text("重新加载") }
                            TextButton(::cancelDateJump) { Text("取消") }
                        }
                    }
                }
            }
            rail.previous?.takeIf {
                canScrub && !rail.held && railDay == null && !model.loading && model.hasLoadedTimeline
            }?.let { previous ->
                LaunchedEffect(previous) {
                    delay(rail.timeout(6000))
                    if (rail.previous === previous) rail.previous = null
                }
                Button({
                    rail.previous = null
                    seek(previous.day, previous)
                }, Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp).heightIn(min = 48.dp)) {
                    Text("回到刚才")
                }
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
    api: YearlyApi,
    memory: Memory,
    selected: Boolean,
    byUpload: Boolean,
    details: Boolean = false,
    editLocked: Boolean = false,
    showUploader: Boolean = false,
    showAges: Boolean = false,
    selecting: Boolean = false,
    showFavorite: Boolean = true,
    badgeEndInset: Dp = 0.dp,
    locateArchive: (() -> Unit)? = null,
) {
    val colors = MaterialTheme.colorScheme
    val typography = MaterialTheme.typography
    val statusBackground = colors.surface.copy(alpha = .94f)
    Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(4.dp))) {
        if (memory.kind == "event") {
            Column(
                Modifier.fillMaxSize().background(colors.primary.copy(alpha = .07f)).padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text("成长日记", color = colors.primary, style = typography.labelSmall)
                Text(memory.label, style = typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(memory.raw.text("content"), color = colors.onSurfaceVariant, style = typography.bodySmall,
                    maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
        } else {
            PreviewImage(api, memory, Modifier.matchParentSize(), showBadge = false, contentScale = ContentScale.Crop,
                backdrop = thumbnailBackdrop())
            val badge = Modifier.align(Alignment.BottomEnd).padding(end = badgeEndInset).padding(5.dp)
            if (memory.type == "video") {
                VideoDurationBadge(memory.videoDuration, badge, compact = true)
            } else if (memory.type == "live_photo") {
                LivePhotoBadge(badge, compact = true)
            }
            if (showFavorite && !selecting && memory.raw.optBoolean("is_favorite")) {
                Icon(Icons.Outlined.Favorite, "已收藏", Modifier.align(Alignment.BottomStart).padding(5.dp)
                    .size(20.dp).background(Color.Black.copy(alpha = .28f), CircleShape).padding(2.dp), tint = Color.White)
            }
            if (editLocked) Icon(Icons.Outlined.Lock, "已锁定编辑",
                Modifier.align(Alignment.TopStart).padding(5.dp).size(20.dp)
                    .background(statusBackground, CircleShape).padding(3.dp), tint = colors.onSurface)
            if (selecting || memory.sharingLocked) {
                Column(Modifier.align(Alignment.TopEnd).padding(end = badgeEndInset).padding(5.dp), horizontalAlignment = Alignment.End,
                    verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    if (selecting) Icon(if (selected) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,
                        if (selected) "已选择" else "未选择", Modifier.size(28.dp).background(statusBackground, CircleShape)
                            .padding(3.dp), tint = colors.primary)
                    if (memory.sharingLocked) Icon(
                        if (memory.adminOnly) Icons.Outlined.AdminPanelSettings else Icons.Outlined.LinkOff,
                        if (memory.adminOnly) "仅管理员可见" else "禁止外链分享",
                        Modifier.size(20.dp).background(statusBackground, CircleShape).padding(3.dp), tint = colors.onSurface)
                }
            }
        }
    }
    if (memory.kind == "media" && (details || showAges || byUpload)) {
        Column(Modifier.padding(horizontal = 4.dp, vertical = 5.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (details && memory.title.isNotBlank()) {
                Text(memory.title, color = colors.onSurface, style = typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (showAges) memory.childAges.forEach { (_, child) ->
                Text(child.name + " · " + child.age, style = typography.bodySmall, color = colors.onSurfaceVariant)
            }
            if (byUpload || showUploader) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Outlined.AccountCircle, null, Modifier.size(13.dp), tint = colors.onSurfaceVariant)
                Text(memory.uploader, style = typography.labelSmall, color = colors.onSurfaceVariant,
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
            val hasAppliedFilters = initial.filterCount > 0
            val selection = if (dateRange) filter else filter.copy(start = "", end = "")
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({
                    if (hasAppliedFilters) {
                        apply(initial.cleared())
                        dismissSheet {}
                    } else {
                        filter = filter.cleared()
                        dateRange = false
                        error = ""
                    }
                }, Modifier.weight(1f).heightIn(min = 48.dp), shape = MaterialTheme.shapes.small,
                    enabled = hasAppliedFilters || selection.filterCount > 0 || dateRange) { Text("清空筛选") }
                Button({
                    if (dateRange && filter.start.isNotBlank() && filter.end.isNotBlank() && filter.start > filter.end)
                        error = "结束日期不能早于开始日期"
                    else {
                        apply(selection)
                        dismissSheet {}
                    }
                }, Modifier.weight(1f).heightIn(min = 48.dp), shape = MaterialTheme.shapes.small) { Text("应用筛选") }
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
