package family.yearly.app

import kotlinx.coroutines.launch
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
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
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import org.json.JSONArray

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

@OptIn(ExperimentalFoundationApi::class, ExperimentalMaterial3Api::class)
@Composable
fun TimelineScreen(
    model: AppModel, navigate: (Destination) -> Unit, listState: LazyListState, selectMedia: Boolean, consumeSelection: () -> Unit,
) {
    val observedAccount by model.api.account.collectAsStateWithLifecycle()
    val account = observedAccount ?: return
    var filtering by remember { mutableStateOf(false) }
    var aiSearching by remember { mutableStateOf(false) }
    var locating by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var selected by rememberSaveable { mutableStateOf<Set<Int>>(emptySet()) }
    var selecting by rememberSaveable { mutableStateOf(false) }
    var selectionQuery by rememberSaveable { mutableIntStateOf(model.filter.hashCode()) }
    LaunchedEffect(selectMedia) {
        if (selectMedia) {
            selecting = true
            selected = emptySet()
            consumeSelection()
        }
    }
    var collapsedMonths by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    var expandedDays by rememberSaveable { mutableStateOf<Map<String, Boolean>>(emptyMap()) }
    var expandAllDays by rememberSaveable { mutableStateOf(false) }
    var dayMenu by remember { mutableStateOf<String?>(null) }
    var deleteSelection by remember { mutableStateOf(false) }
    val swipeSelection by rememberUpdatedState(selected)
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
    val railWidth = if (railDays.size > 1) 44.dp else 0.dp
    val gridStart = 16.dp
    val gridWidth = LocalConfiguration.current.screenWidthDp.dp - railWidth - gridStart - 16.dp
    val columns = ((gridWidth + 10.dp) / 130.dp).toInt().coerceAtLeast(1)
    val monthCounts = remember(groups) { groups.keys.groupingBy { it.take(7) }.eachCount() }
    var railDay by remember { mutableStateOf<String?>(null) }
    var railHeld by remember { mutableStateOf(false) }
    var handledAnchor by rememberSaveable { mutableStateOf("") }
    val located = model.memories.firstOrNull { it.kind == "media" && it.id == filter.anchorMedia }
    LaunchedEffect(listDragged) { if (listDragged) railDay = null }
    val dayIndices =
        remember(groups, collapsedMonths, expandedDays, expandAllDays, columns, model.hasNewer) {
            buildMap<String, Int> {
                var index = if (model.hasNewer) 2 else 1
                var previousMonth = ""
                groups.forEach { (day, rows) ->
                    val month = day.take(7)
                    if (month != previousMonth) {
                        index++
                        previousMonth = month
                    }
                    if (month !in collapsedMonths) {
                        put(day, index++)
                        val count =
                            if (expandedDays[day] ?: expandAllDays) rows.size
                            else minOf(rows.size, 8)
                        index += (count + columns - 1) / columns
                        if (rows.size > 8) index++
                    }
                }
            }
        }
    val readingDay by
        remember(dayIndices, railDays) {
            derivedStateOf {
                val reading =
                    if (!listState.canScrollForward && listState.canScrollBackward) dayIndices.keys.lastOrNull()
                    else dayIndices.entries.lastOrNull { it.value <= listState.firstVisibleItemIndex }?.key
                reading ?: dayIndices.keys.firstOrNull() ?: railDays.firstOrNull().orEmpty()
            }
        }
    fun seek(day: String) {
        collapsedMonths = collapsedMonths - day.take(7)
        railDay = day
    }
    LaunchedEffect(railDay, railHeld, dayIndices, model.loading, listDragged) {
        val day = railDay ?: return@LaunchedEffect
        if (listDragged || model.loading) return@LaunchedEffect
        if (railHeld) delay(80)
        val index = dayIndices[day]
        if (index != null) {
            listState.scrollToItem(index)
            railDay = null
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
            seek(day)
        }
    }
    if (aiSearching) {
        AISearchSheet(model, { aiSearching = false }, locate = { memory ->
            aiSearching = false
            collapsedMonths = collapsedMonths - memory.day.take(7)
            expandedDays = expandedDays + (memory.day to true)
            railDay = memory.day
            model.applyFilter(model.filter.copy(search = "", restriction = null, byUpload = false, start = memory.day, end = memory.day, anchor = "", anchorMedia = null))
        }) { memory ->
            aiSearching = false
            navigate(Destination("media", memory))
        }
    }
    val filterLabels = listOf(
        filter.search,
        model.profiles.filter { it.id in filter.people }.joinToString("、") { it.label },
        model.uploaders.firstOrNull { it.optInt("id") == filter.uploader }?.text("username").orEmpty(),
        typeLabel(filter.type),
        filter.restriction?.label.orEmpty(),
        listOf(filter.start, filter.end).filter(String::isNotBlank).joinToString(" 至 "),
    ).filter(String::isNotBlank)
    val filterCount = listOf(
        filter.search.isNotBlank(), filter.people.isNotEmpty(), filter.uploader != null,
        filter.type.isNotBlank(), filter.restriction != null, filter.start.isNotBlank() || filter.end.isNotBlank(),
    ).count { it }
    Column(Modifier.fillMaxSize()) {
        CompactPageBar(
            "成长时间线",
            actions = {
                if (account.canWrite) TextButton({
                    selecting = !selecting
                    selected = emptySet()
                }) { Text(if (selecting) "取消" else "选择") }
                Box {
                    IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "更多时间线操作") }
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem({ Text("刷新时间线") }, { menu = false; model.refresh() })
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
            },
        )
        TimelineTools(
            filter, filterCount, search = { aiSearching = true }, filterAction = { filtering = true },
            map = { navigate(Destination("map")) },
            sort = { model.applyFilter(it.copy(anchor = "", anchorMedia = null)) },
        )
        if (filterLabels.isNotEmpty()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(filterLabels.joinToString(" · "), Modifier.weight(1f),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton({ model.applyFilter(TimelineFilter()) }) { Text("清除") }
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
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxHeight(),
                contentPadding =
                    PaddingValues(
                        start = gridStart,
                        end = 16.dp,
                        top = 10.dp,
                        bottom = 20.dp,
                    ),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item("timeline-summary") {
                    if (!model.loading || groups.isNotEmpty()) {
                        Row(
                            Modifier.fillMaxWidth().padding(top = 4.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(if (filter.byUpload) "上传记录" else "所有回忆",
                                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("${model.total} 项", style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                if (model.hasNewer)
                    item {
                        OutlinedButton(
                            { model.load(more = true, newer = true) },
                            Modifier.fillMaxWidth(),
                            enabled = !model.loading,
                        ) {
                            Text("加载较新的回忆")
                        }
                    }
                var previousMonth = ""
                groups.forEach { (day, memories) ->
                    val month = day.take(7)
                    if (month != previousMonth) {
                        item("month-$month") {
                            val collapsed = month in collapsedMonths
                            Column(Modifier.fillMaxWidth().semantics {
                                heading()
                                stateDescription = if (collapsed) "已收起" else "已展开"
                            }.clickable(enabled = !selecting) {
                                collapsedMonths = if (collapsed) collapsedMonths - month else collapsedMonths + month
                            }) {
                                Row(Modifier.heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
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
                    if (month !in collapsedMonths) {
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
                                        IconButton({ dayMenu = day }, Modifier.size(44.dp)) {
                                            Icon(Icons.Outlined.MoreHoriz, "$day 的操作", Modifier.size(18.dp),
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
                                                                "允许当天分享"
                                                            else "关闭当天分享"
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
                        val visible =
                            if (expandedDays[day] ?: expandAllDays) memories else memories.take(8)
                        visible.chunked(columns).forEach { row ->
                            item("row-${row.first().key}") {
                                val swipe = if (selecting) Modifier.pointerInput(row.map { it.key }, account, columns) {
                                    var initialIDs: Set<Int> = emptySet()
                                    var start = 0
                                    var x = 0f
                                    fun cellAt(value: Float) = (value * columns / size.width).toInt().coerceIn(0, columns - 1)
                                    detectHorizontalDragGestures(
                                        onDragStart = {
                                            initialIDs = swipeSelection
                                            x = it.x
                                            start = cellAt(it.x)
                                        },
                                        onDragCancel = { selected = initialIDs },
                                    ) { change, amount ->
                                        change.consume()
                                        x += amount
                                        val end = cellAt(x)
                                        val touched = row.filterIndexed { index, _ -> index in minOf(start, end)..maxOf(start, end) }
                                            .filter { it.kind == "media" && account.canEdit(it.raw) }.map { it.id }
                                        selected = (initialIDs + touched).take(200).toSet()
                                    }
                                } else Modifier
                                Row(swipe, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    row.forEach { memory ->
                                        Column(
                                            Modifier.weight(1f)
                                                .clip(RoundedCornerShape(12.dp))
                                                .combinedClickable(
                                                    onClick = {
                                                        if (
                                                            selecting &&
                                                                memory.kind == "media" &&
                                                                account.canEdit(memory.raw)
                                                        ) {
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
                                                        if (
                                                            memory.kind == "media" &&
                                                                account.canEdit(memory.raw)
                                                        ) {
                                                            selecting = true
                                                            if (selected.size < 200)
                                                                selected = selected + memory.id
                                                            else model.error = "一次最多选择 200 项影像"
                                                        }
                                                    },
                                                )
                                        ) {
                                            TimelineCard(model.api, memory, memory.id in selected, filter.byUpload,
                                                model.visitCount(memory))
                                        }
                                    }
                                    repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                                }
                            }
                        }
                        if (memories.size > 8)
                            item("expand-$day") {
                                TextButton(
                                    {
                                        expandedDays =
                                            expandedDays +
                                                (day to !(expandedDays[day] ?: expandAllDays))
                                    },
                                    Modifier.fillMaxWidth(),
                                ) {
                                    Text(
                                        if (expandedDays[day] ?: expandAllDays) "收起当天影像"
                                        else "展开当天其余 ${memories.size - 8} 项"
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
                if (model.nextCursor != null)
                    item {
                        val lastGroup = groups.entries.lastOrNull()
                        val canAutoLoad =
                            lastGroup == null ||
                                (lastGroup.key.take(7) !in collapsedMonths &&
                                    (lastGroup.value.size <= 8 ||
                                        (expandedDays[lastGroup.key] ?: expandAllDays)))
                        LaunchedEffect(model.nextCursor, canAutoLoad) {
                            if (canAutoLoad) model.load(more = true)
                        }
                        TextButton(
                            { model.load(more = true) },
                            Modifier.fillMaxWidth(),
                            enabled = !model.loading,
                        ) {
                            Text(if (model.loading) "正在读取…" else "加载更多回忆")
                        }
                    }
                if (model.loading && model.memories.isNotEmpty())
                    item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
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
                if (model.dates.isEmpty()) Text("当前范围内没有可定位的日期。")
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
private fun TimelineCard(api: YearlyApi, memory: Memory, selected: Boolean, byUpload: Boolean, visitCount: Long?) {
    val colors = MaterialTheme.colorScheme
    val typography = MaterialTheme.typography
    val live = memory.type == "live_photo"
    val video = memory.type == "video"
    val title = memory.title.trim()
    Box(Modifier.fillMaxWidth().aspectRatio(4f / 3f).clip(RoundedCornerShape(14.dp))) {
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
            if (title.isNotEmpty() || video) {
                Row(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().then(
                        if (title.isNotEmpty()) Modifier.background(
                            Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = .70f)))
                        ).padding(top = 20.dp) else Modifier
                    ).padding(start = if (live) 62.dp else 9.dp, end = 8.dp, bottom = 7.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(title, Modifier.weight(1f), color = Color.White, style = typography.labelMedium,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (video) {
                        Row(Modifier.background(Color.Black.copy(alpha = .75f), CircleShape)
                            .padding(horizontal = 7.dp, vertical = 4.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Outlined.PlayArrow, "视频", Modifier.size(13.dp), tint = Color.White)
                            memory.videoDuration?.let { Text(it, color = Color.White, style = typography.labelSmall) }
                        }
                    }
                }
            }
            if (live) {
                Row(Modifier.align(Alignment.BottomStart).padding(7.dp)
                    .background(colors.surface.copy(alpha = .90f), CircleShape).padding(horizontal = 5.dp, vertical = 3.dp),
                    horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.MotionPhotosOn, null, Modifier.size(12.dp), tint = colors.onSurface)
                    Text("LIVE", style = typography.labelSmall, color = colors.onSurface)
                }
            }
            if (memory.kind == "media" && (selected || memory.sharingLocked)) {
                Column(Modifier.align(Alignment.TopEnd).padding(7.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (memory.sharingLocked) Icon(Icons.Outlined.Lock, "禁止分享",
                        Modifier.size(25.dp).background(colors.surface.copy(alpha = .90f), CircleShape).padding(5.dp),
                        tint = colors.onSurface)
                    if (selected) Icon(Icons.Outlined.CheckCircle, "已选择",
                        Modifier.size(28.dp).background(colors.surface, CircleShape).padding(3.dp), tint = colors.primary)
                }
            }
        }
    }
    if (memory.kind == "media") {
        Column(Modifier.padding(top = 5.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            visitCount?.let { count ->
                Text("浏览 $count 次", style = typography.bodySmall, color = colors.onSurfaceVariant)
            }
            memory.children.filter { it.type == "child" }.forEach { child ->
                val age = child.raw.text("age")
                if (age.isNotEmpty()) Text("${child.label} · $age", style = typography.bodySmall, color = colors.onSurfaceVariant)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Icon(Icons.Outlined.AccountCircle, null, Modifier.size(13.dp), tint = colors.onSurfaceVariant)
                Text("上传人 · ${memory.uploader}", style = typography.labelSmall, color = colors.onSurfaceVariant,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (byUpload) {
                memory.uploadedAt?.let {
                    Text("上传于 ${it.toLocalTime().format(java.time.format.DateTimeFormatter.ofPattern("HH:mm"))}",
                        style = typography.labelSmall, color = colors.onSurfaceVariant)
                }
                Text("归档到 ${memory.day}", style = typography.labelSmall, color = colors.onSurfaceVariant)
            }
        }
    }
}

@Composable
internal fun thumbnailBackdrop() = if (MaterialTheme.colorScheme.background.luminance() < .2f)
    Color(0xFF1C1C1E) else Color(0xFFF2F2F7)

@Composable
private fun TimelineTools(
    filter: TimelineFilter,
    count: Int,
    search: () -> Unit,
    filterAction: () -> Unit,
    map: () -> Unit,
    sort: (TimelineFilter) -> Unit,
) {
    var sorting by remember { mutableStateOf(false) }
    val quiet = ButtonDefaults.filledTonalButtonColors(
        containerColor = MaterialTheme.colorScheme.primary.copy(alpha = .09f),
        contentColor = MaterialTheme.colorScheme.primary,
    )
    val searchButton: @Composable (Modifier) -> Unit = { modifier ->
        FilledTonalButton(search, modifier.heightIn(min = 44.dp), colors = quiet, shape = MaterialTheme.shapes.small,
            contentPadding = PaddingValues(horizontal = 12.dp)) {
            Icon(Icons.Outlined.Search, null, Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text("搜索影像", Modifier.weight(1f))
        }
    }
    val actions: @Composable RowScope.() -> Unit = {
        val colors = if (count == 0) quiet else ButtonDefaults.buttonColors()
        Button(filterAction, Modifier.heightIn(min = 44.dp), shape = MaterialTheme.shapes.small,
            colors = colors, contentPadding = PaddingValues(horizontal = 10.dp)) {
            Icon(Icons.Outlined.Tune, null, Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text(if (count == 0) "筛选" else "筛选 $count")
        }
        FilledTonalButton(map, Modifier.heightIn(min = 44.dp), colors = quiet, shape = MaterialTheme.shapes.small,
            contentPadding = PaddingValues(horizontal = 10.dp)) {
            Icon(Icons.Outlined.Map, null, Modifier.size(16.dp))
            Spacer(Modifier.width(4.dp))
            Text("地图")
        }
        Box {
            FilledTonalButton({ sorting = true }, Modifier.heightIn(min = 44.dp).semantics {
                contentDescription = "排序，${if (filter.byUpload) "按上传时间" else "按归档日期"}，${if (filter.ascending) "从旧到新" else "从新到旧"}"
            }, colors = quiet, shape = MaterialTheme.shapes.small, contentPadding = PaddingValues(horizontal = 10.dp)) {
                Icon(if (filter.ascending) Icons.Outlined.ArrowUpward else Icons.Outlined.ArrowDownward, null, Modifier.size(16.dp))
                Spacer(Modifier.width(4.dp))
                Text(if (filter.byUpload) "上传" else "归档")
            }
            DropdownMenu(sorting, { sorting = false }) {
                DropdownMenuItem({ Text("按归档日期") }, { sorting = false; sort(filter.copy(byUpload = false)) },
                    leadingIcon = { if (!filter.byUpload) Icon(Icons.Outlined.Check, null) })
                DropdownMenuItem({ Text("按上传时间") }, { sorting = false; sort(filter.copy(byUpload = true)) },
                    leadingIcon = { if (filter.byUpload) Icon(Icons.Outlined.Check, null) })
                HorizontalDivider()
                DropdownMenuItem({ Text("从新到旧") }, { sorting = false; sort(filter.copy(ascending = false)) },
                    leadingIcon = { if (!filter.ascending) Icon(Icons.Outlined.Check, null) })
                DropdownMenuItem({ Text("从旧到新") }, { sorting = false; sort(filter.copy(ascending = true)) },
                    leadingIcon = { if (filter.ascending) Icon(Icons.Outlined.Check, null) })
            }
        }
    }
    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        if (maxWidth >= (390 * LocalDensity.current.fontScale).dp) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                searchButton(Modifier.weight(1f))
                actions()
            }
        } else Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            searchButton(Modifier.fillMaxWidth())
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), content = actions)
        }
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
    MotionBottomSheet(onDismissRequest = close) { dismissSheet ->
        Column(Modifier.fillMaxWidth().fillMaxHeight(.85f).padding(horizontal = 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("筛选影像", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                TextButton({ dismissSheet {} }) { Text("取消") }
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                SettingsGroup("影像") {
                    if (!map) Field("关键词", filter.search) { filter = filter.copy(search = it) }
                    Choice("影像类型", filter.type, listOf("" to "全部", "photo" to "照片", "video" to "视频", "live_photo" to "实况")) {
                        filter = filter.copy(type = it)
                    }
                    val restrictions = MediaRestriction.entries.filter { isAdmin || it != MediaRestriction.ADMIN_ONLY }
                    Choice("权限范围", filter.restriction?.parameter.orEmpty(),
                        listOf("" to "不限") + restrictions.map { it.parameter to it.label }) { value ->
                        filter = filter.copy(restriction = restrictions.find { it.parameter == value })
                    }
                    Choice("上传人", filter.uploader?.toString().orEmpty(),
                        listOf("" to "全部上传人") + model.uploaders.map { it.getInt("id").toString() to it.text("username") }) {
                        filter = filter.copy(uploader = it.toIntOrNull())
                    }
                }
                SettingsGroup("影像中的家人") {
                    PeoplePicker(model.profiles, filter.people) { filter = filter.copy(people = it) }
                }
                SettingsGroup("日期范围") {
                    DateField("开始日期", filter.start) { filter = filter.copy(start = it); error = "" }
                    DateField("结束日期", filter.end) { filter = filter.copy(end = it); error = "" }
                }
            }
            if (error.isNotBlank()) Text(error, color = MaterialTheme.colorScheme.error)
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton({ filter = TimelineFilter(byUpload = filter.byUpload, ascending = filter.ascending); error = "" },
                    Modifier.weight(1f).heightIn(min = 48.dp)) { Text("清除筛选") }
                Button({
                    if (filter.start.isNotBlank() && filter.end.isNotBlank() && filter.start > filter.end) error = "结束日期不能早于开始日期"
                    else { apply(filter); dismissSheet {} }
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


@OptIn(ExperimentalMaterial3Api::class)
private data class SearchResultPage(val searchId: String, val page: Int, val total: Int, val pageSize: Int, val items: List<Memory>) {
    val pageCount get() = (total + pageSize - 1) / pageSize
}

private fun org.json.JSONObject.searchResultPage() = SearchResultPage(
    getString("search_id"), getInt("page"), getInt("total"), getInt("page_size"), objects("items").map(::Memory),
)

@Composable
private fun AISearchSheet(model: AppModel, close: () -> Unit, locate: (Memory) -> Unit, open: (Memory) -> Unit) {
    var stage by remember { mutableStateOf("waiting") }
    var elapsed by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    val filter = remember { model.filter }
    var query by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<org.json.JSONObject?>(null) }
    var error by remember { mutableStateOf("") }
    var results by remember { mutableStateOf<SearchResultPage?>(null) }
    var streamed by remember { mutableStateOf<List<Memory>>(emptyList()) }
    var paging by remember { mutableStateOf(false) }
    fun changePage(current: SearchResultPage, page: Int) {
        if (busy || paging) return
        paging = true
        error = ""
        scope.launch {
            try {
                results = model.api.getObject("/ai-search/results/${current.searchId}?page=$page", refresh = true).searchResultPage()
                streamed = emptyList()
            }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { error = e.message ?: "翻页失败，请重试" }
            finally { paging = false }
        }
    }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(reload) {
        error = ""
        try { status = model.api.getObject("/ai-search/status", refresh = true) }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { error = e.message ?: "搜索状态读取失败" }
    }
    MotionBottomSheet(onDismissRequest = close) { _ ->
        LazyColumn(Modifier.fillMaxWidth().imePadding().padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            item {
                Text("智能找回忆", style = MaterialTheme.typography.titleLarge)
                Spacer(Modifier.height(10.dp))
                Text("描述一个画面，找回照片和视频里的瞬间。")
            }
            item {
                val labels = buildList {
                    addAll(model.profiles.filter { it.id in filter.people }.map { it.label })
                    if (filter.uploader != null) add("已选上传人")
                    if (filter.type.isNotBlank()) add(when(filter.type) { "video" -> "视频"; "photo" -> "照片"; else -> "Live Photo" })
                    if (filter.start.isNotBlank() || filter.end.isNotBlank()) add("归档日期 ${filter.start} 至 ${filter.end}")
                }
                if (labels.isNotEmpty()) Text("沿用当前筛选：" + labels.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
                OutlinedTextField(query, { query = it.take(200) }, Modifier.fillMaxWidth(), enabled = !busy,
                    label = { Text("描述想找的回忆") }, placeholder = { Text("例如：去年夏天在海边玩沙子") }, maxLines = 4)
            }
            item {
                Button(onClick = {
                    busy = true; error = ""; results = null; streamed = emptyList(); elapsed = 0; stage = "waiting"
                    scope.launch {
                        val progressTask = launch {
                            val started = android.os.SystemClock.elapsedRealtime()
                            while (isActive) {
                                delay(1000)
                                elapsed = ((android.os.SystemClock.elapsedRealtime() - started) / 1000).toInt()
                            }
                        }
                        try {
                            val body = json("query" to query.trim(), "child_ids" to JSONArray(filter.people.toList()))
                            filter.uploader?.let { body.put("owner_id", it) }
                            if (filter.type.isNotBlank()) body.put("media_type", filter.type)
                            if (filter.start.isNotBlank()) body.put("start", filter.start + "T00:00:00")
                            if (filter.end.isNotBlank()) body.put("end", java.time.LocalDate.parse(filter.end).plusDays(1).toString() + "T00:00:00")
                            results = model.api.searchMemories(body, onStage = { stage = it }) { streamed = streamed + it }.searchResultPage()
                            streamed = emptyList()
                        } catch (e: CancellationException) { throw e }
                        catch (e: Exception) { error = e.message ?: "搜索失败，请重试" }
                        finally { progressTask.cancel(); busy = false }
                    }
                }, enabled = !busy && !paging && query.isNotBlank() && status?.optBoolean("enabled") == true && (status?.optInt("total") ?: 0) > 0,
                    modifier = Modifier.fillMaxWidth()) {
                    if (busy) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    Text(if (busy) "正在寻找…" else "查找回忆")
                }
            }
            if (busy) item {
                val label = when (stage) {
                    "understanding" -> "正在理解描述…"
                    "matching" -> "正在查找候选影像…"
                    else -> "正在提交搜索…"
                }
                LinearProgressIndicator(Modifier.fillMaxWidth())
                Text("$label · 已等待 $elapsed 秒", style = MaterialTheme.typography.bodySmall)
            }
            item {
                val current = status
                Text(if (current == null) "正在读取搜索状态…" else if (!current.optBoolean("enabled")) "智能搜索尚未启用，请管理员配置 OpenAI API Key 并建立索引"
                    else "已分析 ${current.optInt("indexed")} / ${current.optInt("total")} 项影像", style = MaterialTheme.typography.bodySmall)
                TextButton({ reload++ }, enabled = !busy) { Text("刷新状态") }
                Text("输入完整批次名可直接查找影像。画面搜索仅匹配已分析的影像，视频和实况照片中的短暂动作可能遗漏。", style = MaterialTheme.typography.bodySmall)
                if (error.isNotBlank()) Text(error, color = MaterialTheme.colorScheme.error)
            }
            val currentPage = results
            if (currentPage != null || streamed.isNotEmpty()) {
                val items = streamed.ifEmpty { currentPage?.items.orEmpty() }
                item { Text(if (streamed.isNotEmpty()) "已收到 ${streamed.size} 项结果" else "已找到 ${currentPage?.total ?: 0} 项相关回忆") }
                if (currentPage != null && currentPage.pageCount > 1 && streamed.isEmpty()) item {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        TextButton({ changePage(currentPage, currentPage.page - 1) }, enabled = !paging && currentPage.page > 1) { Text("上一页") }
                        Text("第 ${currentPage.page} / ${currentPage.pageCount} 页")
                        TextButton({ changePage(currentPage, currentPage.page + 1) }, enabled = !paging && currentPage.page < currentPage.pageCount) { Text("下一页") }
                    }
                }
                if (currentPage != null && items.isEmpty()) item {
                    Text("没有找到相关影像，试试描述场景、物体或动作，或放宽时间线筛选。")
                }
                items(items.size, key = { items[it].id }) { index ->
                    val memory = items[index]
                    Card(onClick = { open(memory) }) {
                        PreviewImage(model.api, memory, Modifier.fillMaxWidth().height(200.dp))
                        Text(memory.day + if (memory.type == "video") " · 视频" else "", Modifier.padding(12.dp))
                        TextButton({ locate(memory) }) { Text("在时间线查看") }
                    }
                }
            } else if (!busy) item {
                Column {
                    listOf("在草地上奔跑的小狗", "吹生日蜡烛的视频", "穿黄色雨衣踩水坑").forEach { sample ->
                        TextButton({ query = sample }) { Text(sample) }
                    }
                }
            }
            item { Spacer(Modifier.height(28.dp)) }
        }
    }
}
