package family.yearly.app

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.foundation.background
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.documentfile.provider.DocumentFile
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import coil.imageLoader
import coil.memory.MemoryCache
import coil.request.ImageRequest
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request

@OptIn(
    androidx.compose.foundation.ExperimentalFoundationApi::class,
    ExperimentalLayoutApi::class,
    ExperimentalMaterial3Api::class,
)
@Composable
fun MediaScreen(
    model: AppModel,
    initial: Memory,
    close: () -> Unit,
    navigate: (Destination) -> Unit,
    locate: (Memory) -> Unit,
    collection: List<Memory>,
    mapPreview: MapPreview?,
    albumSource: Destination? = null,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val context = LocalContext.current
    var mapItems by remember(initial.key, mapPreview) { mutableStateOf(collection) }
    var mapPage by remember(initial.key, mapPreview) { mutableIntStateOf(mapPreview?.page ?: 1) }
    var mapTotal by remember(initial.key, mapPreview) { mutableIntStateOf(mapPreview?.total ?: 0) }
    var mapError by remember(initial.key, mapPreview) { mutableStateOf(false) }
    var mapRetry by remember(initial.key, mapPreview) { mutableIntStateOf(0) }
    val feed = albumSource?.album
    val dataset = remember(initial.key, mapItems, model.memories, feed?.rows) {
        val albumItems = feed?.rows
        (albumItems ?: mapItems.takeIf { it.isNotEmpty() } ?: model.memories).filter { it.kind == "media" }
            .let { if (it.any { row -> row.id == initial.id }) it else listOf(initial) }
    }
    val pager =
        rememberPagerState(
            initialPage = dataset.indexOfFirst { it.id == initial.id }.coerceAtLeast(0)
        ) {
            dataset.size
        }
    val memory = dataset[pager.currentPage.coerceIn(dataset.indices)]
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateFlow.collectAsState()
    var lastVisitedMediaId by rememberSaveable(initial.key) { mutableIntStateOf(0) }
    fun viewed(item: Memory) {
        if (lastVisitedMediaId == item.id) return
        lastVisitedMediaId = item.id
        model.recordMediaVisit(item.id)
        val notice = item.raw.takeIf { it.optBoolean("unread") }?.optionalInt("notice_id") ?: return
        model.markNoticesRead(listOf(notice)) {
            if (feed != null) feed.markRead(listOf(notice)) else item.raw.put("unread", false)
        }
    }
    val detailsScroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    val nearEdge = pager.settledPage >= dataset.lastIndex - 1
    val fromTimeline = collection.isEmpty() && model.memories.any { it.kind == "media" && it.id == initial.id }
    LaunchedEffect(nearEdge, model.nextCursor, fromTimeline) {
        if (nearEdge && fromTimeline && dataset.size > 1 && model.nextCursor != null) model.load(more = true)
    }
    LaunchedEffect(nearEdge, feed?.next) {
        if (nearEdge && feed != null && feed.next != null && feed.failure.isEmpty()) {
            feed.load(model, albumSource, AlbumLoad.OLDER)
        }
    }
    LaunchedEffect(nearEdge, mapPreview, mapPage, mapRetry) {
        if (nearEdge && mapPreview != null && mapItems.size < mapTotal) {
            mapError = false
            try {
                val page = model.api.getObject("${mapPreview.path}&page=${mapPage + 1}", refresh = true)
                val added = page.objects("items").map(::Memory).filter { row -> mapItems.none { it.id == row.id } }
                mapItems = mapItems + added
                mapTotal = if (added.isEmpty()) mapItems.size else page.getInt("total")
                mapPage++
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                mapError = true
            }
        }
    }
    LaunchedEffect(memory.id) { detailsScroll.scrollTo(0) }
    var zoomed by remember(memory.id) { mutableStateOf(false) }
    var resetZoom by remember(memory.id) { mutableIntStateOf(0) }
    val window = (context as android.app.Activity).window
    DisposableEffect(window) {
        val statusColor = window.statusBarColor
        val navigationColor = window.navigationBarColor
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        val lightStatus = bars.isAppearanceLightStatusBars
        val lightNavigation = bars.isAppearanceLightNavigationBars
        window.statusBarColor = Color.Black.toArgb()
        window.navigationBarColor = Color.Black.toArgb()
        bars.isAppearanceLightStatusBars = false
        bars.isAppearanceLightNavigationBars = false
        onDispose {
            window.statusBarColor = statusColor
            window.navigationBarColor = navigationColor
            bars.isAppearanceLightStatusBars = lightStatus
            bars.isAppearanceLightNavigationBars = lightNavigation
        }
    }

    var menu by remember { mutableStateOf(false) }
    var trash by remember { mutableStateOf(false) }
    var restore by remember { mutableStateOf<MediaFile?>(null) }
    var reorder by remember { mutableStateOf(false) }
    val directoryPicker =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
            if (uri != null) model.run { exportOriginals(context, model.api, memory, uri) }
        }
    val density = LocalDensity.current
    val collapsedThreshold = with(density) { 20.dp.toPx() }
    val detailsVisible = detailsScroll.value > collapsedThreshold
    var controlsHidden by remember { mutableStateOf(false) }
    val showPhotoOnly = controlsHidden && memory.type == "photo" && !detailsVisible
    LaunchedEffect(detailsVisible, memory.type) {
        if (detailsVisible || memory.type != "photo") controlsHidden = false
    }
    androidx.activity.compose.BackHandler(showPhotoOnly) { controlsHidden = false }
    fun toggleDetails() {
        val target = if (detailsScroll.value > collapsedThreshold) 0 else detailsScroll.maxValue
        if (zoomed) { resetZoom++; zoomed = false }
        scope.launch { detailsScroll.animateScrollTo(target) }
    }
    val canEdit = account?.canEdit(memory.raw) == true
    val canShare = canEdit && !memory.sharingLocked
    var favorite by remember(memory.id) { mutableStateOf(memory.raw.optBoolean("is_favorite")) }
    LaunchedEffect(memory.id) {
        runCatching { model.api.getObject("/media/${memory.id}", true) }
            .onSuccess { favorite = it.optBoolean("is_favorite") }
    }
    val edit = { navigate(Destination("media-edit", memory)) }
    val share = { navigate(Destination("shares", ids = setOf(memory.id))) }
    val compact = LocalConfiguration.current.screenWidthDp / density.fontScale.coerceAtLeast(1f) < 340f
    Column(Modifier.fillMaxSize().background(Color.Black)) {
        if (!showPhotoOnly) CompactPageBar(
                    memory.label,
                    close,
                    immersive = true,
                    compactTitle = compact && density.fontScale >= 1.3f,
                    actions = {
                        Box {
                            IconButton({ menu = true }, enabled = !model.busy) {
                                Icon(Icons.Outlined.MoreHoriz, "影像操作")
                            }
                            DropdownMenu(menu, { menu = false }) {
                                DropdownMenuItem(
                                    { Text("保存原件到相册") },
                                    {
                                        menu = false
                                        if (Build.VERSION.SDK_INT >= 29)
                                            model.run {
                                                exportToGallery(context, model.api, memory)
                                            }
                                        else directoryPicker.launch(null)
                                    },
                                )
                                DropdownMenuItem(
                                    { Text("导出原件到文件夹") },
                                    {
                                        menu = false
                                        directoryPicker.launch(null)
                                    },
                                )
                                memory.files.forEach { file ->
                                    DropdownMenuItem(
                                        { Text("查看原文件 · ${file.name}") },
                                        {
                                            menu = false
                                            model.run {
                                                val resource =
                                                    model.api.resource(memory, file, "original")
                                                if (resource.url != null)
                                                    context.startActivity(
                                                        Intent(
                                                            Intent.ACTION_VIEW,
                                                            Uri.parse(resource.url),
                                                        )
                                                    )
                                                else {
                                                    model.error = resource.message
                                                    restore = file
                                                }
                                            }
                                        },
                                    )
                                }
                                if (canEdit) {
                                    DropdownMenuItem(
                                        { Text("整理与移动") },
                                        {
                                            menu = false
                                            navigate(
                                                Destination("organize", ids = setOf(memory.id))
                                            )
                                        },
                                    )
                                    DropdownMenuItem(
                                        { Text("调整顺序") },
                                        {
                                            menu = false
                                            reorder = true
                                        },
                                    )
                                    DropdownMenuItem(
                                        { Text("移入回收站") },
                                        {
                                            menu = false
                                            trash = true
                                        },
                                    )
                                }
                                DropdownMenuItem(
                                    { Text("修改日志") },
                                    {
                                        menu = false
                                        navigate(
                                            Destination(
                                                "audit",
                                                raw = json("id" to memory.id),
                                                resource = "media",
                                            )
                                        )
                                    },
                                )
                            }
                        }
                    },
        )
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val height = maxHeight
            val travel = with(density) { (height * .64f).roundToPx() }
            Column(Modifier.fillMaxSize().verticalScroll(detailsScroll, enabled = !zoomed)) {
                val offset = detailsScroll.value.coerceAtMost(travel)
                Box(Modifier.fillMaxWidth().height(height)) {
                    HorizontalPager(
                        pager,
                        Modifier.fillMaxWidth().height(height - with(density) { offset.toDp() })
                            .graphicsLayer { translationY = offset.toFloat() }.clipToBounds(),
                        pageSpacing = 12.dp,
                        beyondBoundsPageCount = 1,
                        userScrollEnabled = !zoomed,
                        key = { dataset[it].id },
                    ) { index ->
                        val active = pager.settledPage == index
                        MediaCanvas(model.api, dataset[index], active, height, if (active) resetZoom else 0,
                            onPhotoTap = { if (!detailsVisible) controlsHidden = !controlsHidden },
                            onDisplayed = if (active && pager.currentPage == index && !pager.isScrollInProgress &&
                                lifecycle.isAtLeast(Lifecycle.State.RESUMED)) ({ viewed(dataset[index]) }) else null) {
                            if (active) zoomed = it
                        }
                    }
                }
                if (detailsScroll.value > 0) {
                    CaptureDetails(
                        model.api, memory,
                        Modifier.fillMaxWidth().heightIn(min = height * .64f),
                        edit = if (account?.canEdit(memory.raw) == true) ({ navigate(Destination("media-edit", memory)) }) else null,
                    )
                } else {
                    Spacer(Modifier.height(height * .64f))
                }
            }
        }
        if (!showPhotoOnly) Surface(color = Color.Black, contentColor = Color.White) {
            val secondary = Color.White.copy(alpha = .85f)
            val position = memory.raw.optJSONObject("media_position")
            val withinDay = if (position != null) "当天 ${position.optInt("day_index")} / ${position.optInt("day_total")}"
                else if (fromTimeline && !model.filter.byUpload && memory.day != "日期未知") {
                    val sameDay = dataset.filter { it.day == memory.day }
                    val hasMoreInDay = (model.hasNewer && dataset.first().day == memory.day) ||
                        (model.nextCursor != null && dataset.last().day == memory.day)
                    val label = if (hasMoreInDay) "当天已加载" else "当天"
                    "$label ${sameDay.indexOfFirst { it.id == memory.id } + 1} / ${sameDay.size}"
                } else null
            val overall = when {
                mapPreview != null -> "全部 ${pager.currentPage + 1} / $mapTotal"
                position != null -> "全部 ${position.optInt("index")} / ${position.optInt("total")}"
                fromTimeline && (model.nextCursor != null || model.hasNewer) -> "已加载 ${pager.currentPage + 1} / ${dataset.size}"
                else -> "全部 ${pager.currentPage + 1} / ${dataset.size}"
            }
            Column(Modifier.fillMaxWidth().padding(horizontal = if (compact) 8.dp else 16.dp).padding(bottom = 10.dp),
                horizontalAlignment = Alignment.CenterHorizontally) {
                if (feed != null && feed.failure.isNotEmpty()) {
                    TextButton({ scope.launch { feed.load(model, albumSource, feed.retry) } }) { Text("重试读取后续影像") }
                }
                if (mapError) TextButton({ mapRetry++ }) { Text("重试读取后续影像") }
                if (memory.sharingLocked) Text("禁止外链分享", style = MaterialTheme.typography.labelSmall)
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage - 1) } },
                        enabled = !zoomed && pager.currentPage > 0) { Icon(Icons.Outlined.ChevronLeft, "上一项影像") }
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                        TextButton(::toggleDetails, Modifier.semantics {
                            stateDescription = if (detailsVisible) "收起影像详情" else "查看影像详情"
                        }, colors = ButtonDefaults.textButtonColors(contentColor = Color.White),
                            contentPadding = PaddingValues(horizontal = 4.dp)) {
                            Icon(Icons.Outlined.Info, null, Modifier.size(if (compact) 16.dp else 19.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(memory.previewDateTime, textAlign = TextAlign.Center,
                                style = when {
                                    compact && density.fontScale >= 1.3f -> MaterialTheme.typography.bodySmall
                                    compact -> MaterialTheme.typography.bodyMedium
                                    else -> MaterialTheme.typography.titleMedium
                                })
                        }
                        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally)) {
                            if (withinDay != null) Text(withinDay, color = secondary, style = MaterialTheme.typography.bodySmall)
                            Text(overall, color = secondary, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage + 1) } },
                        enabled = !zoomed && pager.currentPage < dataset.lastIndex) { Icon(Icons.Outlined.ChevronRight, "下一项影像") }
                }
                if (zoomed) TextButton({ resetZoom++; zoomed = false },
                    colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) {
                    Text("适应屏幕")
                } else Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    PhotoAction(if (favorite) "已收藏" else "收藏",
                        if (favorite) Icons.Outlined.Favorite else Icons.Outlined.FavoriteBorder,
                        label = if (favorite) "取消收藏" else "收藏", enabled = !model.busy,
                        tint = if (favorite) Color(0xFFFF7886) else Color.White) {
                        val next = !favorite
                        model.run {
                            val response = model.api.write("/media/${memory.id}/favorite", if (next) "PUT" else "DELETE")
                            favorite = response.getBoolean("is_favorite")
                            memory.raw.put("is_favorite", favorite)
                            model.memories.firstOrNull { it.key == memory.key }?.raw?.put("is_favorite", favorite)
                        }
                    }
                    PhotoAction("补记", Icons.Outlined.ChatBubbleOutline, label = "家人补记") {
                        navigate(Destination("family-notes", item = memory))
                    }
                    if (albumSource?.page != "archive") {
                        PhotoAction("归档日", Icons.Outlined.CalendarToday, label = "跳到归档位置") { locate(memory) }
                    }
                    if (canEdit) PhotoAction("编辑", Icons.Outlined.Edit, action = edit)
                    else PhotoAction("信息", Icons.Outlined.Info, action = ::toggleDetails)
                    if (canShare) PhotoAction("分享", Icons.Outlined.IosShare, action = share)
                }
            }
        }
    }
    if (trash)
        ConfirmDialog("移入回收站", "可在回收站恢复这张影像。", "移入回收站", { trash = false }) {
            trash = false
            model.run {
                model.change("/media/${memory.id}", "DELETE")
                close()
            }
        }
    restore?.let { file ->
        ConfirmDialog("解冻原件", "原件已深度归档，解冻通常需要 48 小时，完成后可下载 1 天。", "申请解冻", { restore = null }) {
            restore = null
            model.run {
                val result = model.api.write("/media/${memory.id}/files/${file.id}/restore", "POST")
                model.error = result.text("message", "解冻申请已提交")
            }
        }
    }
    if (reorder)
        MotionBottomSheet(onDismissRequest = { reorder = false }) { dismissSheet ->
            Column(Modifier.padding(20.dp).verticalScroll(rememberScrollState())) {
                Text("移到下列影像之前", style = MaterialTheme.typography.titleLarge)
                dataset
                    .filter {
                        it.id != memory.id &&
                            it.day == memory.day &&
                            it.folder == memory.folder &&
                            account?.canEdit(it.raw) == true
                    }
                    .forEach { target ->
                        TextButton({
                            dismissSheet {}
                            model.run {
                                model.change(
                                    "/media/reorder",
                                    "POST",
                                    json(
                                        "media_ids" to listOf(memory.id),
                                        "target_id" to target.id,
                                        "placement" to "before",
                                    ),
                                )
                                close()
                            }
                        }) {
                            Text("${target.label} · #${target.id}")
                        }
                    }
                Spacer(Modifier.height(30.dp))
            }
        }
}

private val captureDateFormat = DateTimeFormatter.ofPattern("yyyy年M月d日 EEEE HH:mm", Locale.SIMPLIFIED_CHINESE)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CaptureDetails(api: YearlyApi, memory: Memory, modifier: Modifier, edit: (() -> Unit)?) {
    var attempt by remember(memory.id) { mutableIntStateOf(0) }
    var error by remember(memory.id) { mutableStateOf("") }
    val detail by produceState<Memory?>(null, memory.id, attempt) {
        error = ""
        try {
            value = Memory(api.getObject("/media/${memory.id}", refresh = attempt > 0))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "无法读取拍摄信息"
        }
    }
    val current = detail?.takeIf { it.id == memory.id } ?: memory
    val row = current.raw
    val rawMetadata = row.optJSONObject("metadata")?.optJSONObject("raw_metadata")
    val original = rawMetadata?.optJSONObject("original") ?: rawMetadata
    val tags = listOfNotNull(original, original?.optJSONObject("{Exif}"))
    fun tag(vararg keys: String): String? = tags.firstNotNullOfOrNull { source ->
        keys.firstNotNullOfOrNull { key ->
            source.optJSONArray(key)?.optString(0)?.takeIf(String::isNotBlank)
                ?: source.text(key).takeIf(String::isNotBlank)
        }
    }
    fun number(vararg keys: String): String? = tag(*keys)?.let { value ->
        val parts = value.split('/', limit = 2)
        val result = if (parts.size == 1) parts[0].toDoubleOrNull()
            else parts[0].toDoubleOrNull()?.let { n -> parts[1].toDoubleOrNull()?.takeIf { it != 0.0 }?.let { n / it } }
        result?.takeIf { it.isFinite() }?.let { java.text.DecimalFormat("0.##").format(it) }
    }
    val camera = listOf(row.text("device_make"), row.text("device_model")).filter(String::isNotBlank).distinct().joinToString(" ")
    val location = row.text("capture_location").ifBlank { row.text("location_name") }
    val swapsAxes = tag("Orientation")?.let {
        it.toIntOrNull() in 5..8 || it.endsWith("rotate 90 cw", ignoreCase = true) || it.endsWith("rotate 270 cw", ignoreCase = true)
    } == true
    val width = row.optInt(if (swapsAxes) "height" else "width")
    val height = row.optInt(if (swapsAxes) "width" else "height")
    val file = current.primary
    val captureDate = if (row.optBoolean("time_unknown")) null else
        runCatching { LocalDateTime.parse(row.text("corrected_taken_at_local").ifEmpty { row.text("taken_at_local") }.take(19)) }.getOrNull()
    var showOriginalFacts by remember(memory.id) { mutableStateOf(false) }
    var showLocation by remember(memory.id) { mutableStateOf(false) }
    val lat = row.optDouble("latitude")
    val lon = row.optDouble("longitude")
    val point = if (lat.isFinite() && lon.isFinite()) remember(lat, lon, location) {
        PhotoMapGroup(json("id" to "capture", "latitude" to lat, "longitude" to lon, "count" to 1, "name" to location.ifBlank { "拍摄位置" }))
    } else null
    val bounds = remember(lat, lon) { point?.let { json("south" to lat, "north" to lat, "west" to lon, "east" to lon) } }
    val panel = thumbnailBackdrop()
    Column(modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (row.text("remark").isNotBlank()) Surface(shape = MaterialTheme.shapes.medium, color = panel) {
            Text(row.text("remark"), Modifier.fillMaxWidth().padding(16.dp))
        }
        Surface(shape = MaterialTheme.shapes.medium, color = panel) {
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(captureDate?.format(captureDateFormat) ?: "拍摄时间未知", style = MaterialTheme.typography.titleMedium)
                        if (captureDate == null && current.day != "日期未知")
                            Text("归档日期 · ${current.day}", style = MaterialTheme.typography.bodySmall)
                        file?.let { SelectionContainer { Text(it.name, style = MaterialTheme.typography.bodySmall) } }
                    }
                    if (edit != null) TextButton(edit) { Text("编辑") }
                }
                HorizontalDivider()
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(camera.ifBlank { typeLabel(current.type) }, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    file?.name?.substringAfterLast('.', "")?.takeIf { it.isNotBlank() }?.let { extension ->
                        Surface(shape = CircleShape, color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .15f)) {
                            Text(extension.uppercase(Locale.ROOT), Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                                style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
                tag("LensModel", "com.apple.quicktime.camera.lens_model")?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                val facts = listOfNotNull(
                    if (width > 0 && height > 0) "$width × $height" else null,
                    current.videoDuration, file?.let { byteLabel(it.size) },
                )
                if (facts.isNotEmpty()) Text(facts.joinToString(" · "), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                val captureFacts = listOf(
                    number("ISO", "ISOSpeedRatings", "PhotographicSensitivity")?.let { "ISO $it" },
                    number("FocalLenIn35mmFilm", "FocalLengthIn35mmFormat", "FocalLength")?.let { "$it mm" },
                    number("FNumber")?.let { "ƒ$it" },
                    tag("ExposureTime")?.let { "$it s" },
                    number("ExposureBiasValue", "ExposureCompensation")?.let { "$it EV" },
                ).filterNotNull()
                if (captureFacts.isNotEmpty()) {
                    HorizontalDivider()
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        captureFacts.forEach { Text(it, style = MaterialTheme.typography.bodySmall) }
                    }
                }
                if (error.isNotEmpty()) {
                    Text(error, color = MaterialTheme.colorScheme.error)
                    TextButton({ attempt++ }) { Text("重试详情") }
                } else if (detail == null) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }
        if (point != null) Surface(onClick = { showLocation = true }, shape = MaterialTheme.shapes.medium, color = panel) {
            Column(Modifier.fillMaxWidth()) {
                PhotoMapCanvas(listOf(point), bounds, Modifier.height(136.dp), interactive = false) {}
                ListItem(headlineContent = { Text(point.title) }, leadingContent = { Icon(Icons.Outlined.LocationOn, null) },
                    trailingContent = { Icon(Icons.Outlined.ChevronRight, "查看拍摄位置") },
                    colors = ListItemDefaults.colors(containerColor = panel))
            }
        } else if (location.isNotBlank()) Surface(shape = MaterialTheme.shapes.medium, color = panel) {
            Text(location, Modifier.fillMaxWidth().padding(16.dp), style = MaterialTheme.typography.bodySmall)
        }
        if (current.files.isNotEmpty()) Surface(shape = MaterialTheme.shapes.medium, color = panel) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
                TextButton({ showOriginalFacts = !showOriginalFacts }) { Text(if (showOriginalFacts) "收起原件信息" else "原件与校验值") }
                if (showOriginalFacts) SelectionContainer {
                    Column(Modifier.padding(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        current.files.forEach { resource ->
                            Text(resource.name, style = MaterialTheme.typography.bodySmall)
                            Text("${resource.mime} · ${byteLabel(resource.size)}", style = MaterialTheme.typography.bodySmall)
                            Text("SHA-256 ${resource.sha256}\nCRC64 ${resource.crc64}", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }
        }
    }
    if (showLocation && point != null) {
        MotionBottomSheet(onDismissRequest = { showLocation = false }) { dismiss ->
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(point.title, style = MaterialTheme.typography.titleLarge)
                PhotoMapCanvas(listOf(point), bounds) {}
                SelectionContainer { Text("%.5f, %.5f".format(lat, lon)) }
                Button({ dismiss {} }, Modifier.fillMaxWidth()) { Text("完成") }
            }
        }
    }

}

@Composable
internal fun MediaCanvas(
    api: YearlyApi, memory: Memory, active: Boolean, height: Dp, resetZoom: Int,
    inTrash: Boolean = false, onPhotoTap: (() -> Unit)? = null,
    onDisplayed: (() -> Unit)? = null, onZoom: (Boolean) -> Unit,
) {
    val currentPhotoTap by rememberUpdatedState(onPhotoTap)
    val video = memory.type == "video"
    val live = memory.type == "live_photo"
    val file = memory.primary
    val motionFile = if (live) memory.motion else file
    val context = LocalContext.current
    val thumbnailKey = previewImageKey(api, memory.id, file?.id, "thumbnail")
    val cachedThumbnail = remember(thumbnailKey, inTrash) {
        if (inTrash) null else context.imageLoader.memoryCache?.get(MemoryCache.Key(thumbnailKey))?.bitmap?.asImageBitmap()
    }
    var play by remember(memory.id, active, motionFile?.id) {
        mutableStateOf(active && (video || live) && motionFile != null)
    }
    var restart by remember(memory.id) { mutableIntStateOf(0) }
    var retryImage by remember(memory.id) { mutableIntStateOf(0) }
    var playbackError by remember(memory.id, active, restart) { mutableStateOf("") }
    var rendered by remember(memory.id, active, restart) { mutableStateOf(false) }
    var ended by remember(memory.id, active, restart) { mutableStateOf(false) }
    var zoom by remember(memory.id, active, resetZoom) { mutableFloatStateOf(1f) }
    var offset by remember(memory.id, active, resetZoom) { mutableStateOf(androidx.compose.ui.geometry.Offset.Zero) }
    val thumbnail by rememberPreviewResource(api, memory.id, file?.id, "thumbnail", retryImage, inTrash = inTrash)
    val preview by rememberPreviewResource(api, memory.id, file?.id, "preview", retryImage, active && !video, inTrash)
    val motion by rememberPreviewResource(api, memory.id, motionFile?.id, "preview", restart, active && play, inTrash)
    var thumbnailReady by remember(memory.id, retryImage) { mutableStateOf(false) }
    var thumbnailFailed by remember(memory.id, retryImage) { mutableStateOf(false) }
    var previewReady by remember(memory.id, retryImage, active) { mutableStateOf(false) }
    var previewFailed by remember(memory.id, retryImage, active) { mutableStateOf(false) }
    val stillReady = thumbnailReady || previewReady || cachedThumbnail != null
    val imagePending = file != null && (
        thumbnail == null || thumbnail?.url != null && !thumbnailReady && !thumbnailFailed ||
        active && !video && (preview == null || preview?.url != null && !previewReady && !previewFailed)
    )
    val failed = playbackError.ifBlank { motion?.takeIf { it.url == null }?.message.orEmpty() }
    val preparing = play && !rendered && failed.isEmpty()
    val showPlayer = active && play && !(live && ended && stillReady)
    val showPoster = !showPlayer || !rendered
    // Preloaded neighbors and a URL alone are not a view. Wait for the visible canvas to draw.
    if (active && onDisplayed != null && (if (showPoster) stillReady else rendered)) {
        val displayed by rememberUpdatedState(onDisplayed)
        LaunchedEffect(memory.id) {
            withFrameNanos { }
            displayed()
        }
    }
    fun replay() {
        if (motionFile == null) {
            playbackError = if (live) "实况照片缺少配对资源。" else "影像原件不可用。"
        } else {
            restart++
            play = true
        }
    }
    Box(Modifier.fillMaxSize().clipToBounds(), contentAlignment = Alignment.Center) {
        var frame = Modifier.fillMaxWidth()
        if (!video) frame = frame.wrapContentHeight(Alignment.CenterVertically, unbounded = true).height(height)
        else frame = frame.fillMaxHeight()
        if (active && !video) {
            frame = frame.pointerInput(memory.id, resetZoom) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    do {
                        val event = awaitPointerEvent()
                        if (event.changes.count { it.pressed } >= 2 || zoom > 1f) {
                            zoom = (zoom * event.calculateZoom()).coerceIn(1f, 4f)
                            offset = if (zoom <= 1f) androidx.compose.ui.geometry.Offset.Zero else offset + event.calculatePan()
                            onZoom(zoom > 1f)
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                }
            }.pointerInput(memory.id, resetZoom) {
                detectTapGestures(
                    onTap = when {
                        live -> ({ replay() })
                        onPhotoTap != null -> ({ currentPhotoTap?.invoke() })
                        else -> null
                    },
                    onDoubleTap = {
                        zoom = if (zoom > 1f) 1f else 2f
                        offset = androidx.compose.ui.geometry.Offset.Zero
                        onZoom(zoom > 1f)
                    },
                )
            }.graphicsLayer {
                scaleX = zoom
                scaleY = zoom
                translationX = offset.x
                translationY = offset.y
            }
        }
        Box(frame) {
            if (showPoster && cachedThumbnail != null && !thumbnailReady && !previewReady) {
                Image(cachedThumbnail, "影像预览", Modifier.matchParentSize(), contentScale = ContentScale.Fit)
            }
            thumbnail?.url?.let { url ->
                val showThumbnail = showPoster && !previewReady
                AsyncImage(rememberPreviewImageRequest(api, memory.id, file?.id, url, "thumbnail", inTrash), if (showThumbnail) "影像预览" else null,
                    Modifier.matchParentSize().graphicsLayer { alpha = if (showThumbnail) 1f else 0f },
                    contentScale = ContentScale.Fit,
                    onSuccess = { thumbnailReady = true }, onError = { thumbnailFailed = true })
            }
            preview?.url?.let { url ->
                val showPreview = showPoster && previewReady
                AsyncImage(rememberPreviewImageRequest(api, memory.id, file?.id, url, "preview", inTrash), if (showPreview) "影像预览" else null,
                    Modifier.matchParentSize().graphicsLayer { alpha = if (showPreview) 1f else 0f },
                    contentScale = ContentScale.Fit,
                    onSuccess = { previewReady = true }, onError = { previewFailed = true })
            }
            if (showPlayer) motion?.url?.let { url ->
                key(restart, url) {
                    NativePlayer(
                        url, rendered, onFirstFrame = { rendered = true }, onEnd = { ended = true },
                        onError = { playbackError = it; play = false; rendered = false }, controls = video, loopVideo = video,
                        startMs = if (video) (memory.raw.optDouble("search_hit_seconds", 0.0) * 1000).toLong() else 0L,
                    )
                }
            }
        }
        if (active && video && (!play || !rendered)) {
            Surface(Modifier.size(64.dp), shape = CircleShape, color = Color.Black.copy(alpha = .66f), contentColor = Color.White) {
                if (preparing) {
                    Box(contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(26.dp), color = Color.White, strokeWidth = 2.dp)
                    }
                } else {
                    IconButton(::replay, Modifier.fillMaxSize()) { Icon(Icons.Outlined.PlayArrow, "播放视频", Modifier.size(36.dp)) }
                }
            }
        } else if (active && !video && !stillReady && (!rendered || ended && !imagePending)) {
            if (imagePending) CircularProgressIndicator(Modifier.size(26.dp), color = Color.White, strokeWidth = 2.dp)
            else TextButton({ retryImage++ }, colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) { Text("重试预览") }
        }
        if (active && live) {
            TextButton(::replay, Modifier.align(Alignment.TopStart).padding(12.dp),
                colors = ButtonDefaults.textButtonColors(containerColor = Color.White.copy(alpha = .17f), contentColor = Color.White)) {
                Icon(Icons.Outlined.MotionPhotosOn, null, Modifier.size(16.dp))
                Spacer(Modifier.width(5.dp))
                Text("LIVE")
            }
        }
        if (active && (failed.isNotBlank() || live && preparing)) {
            Surface(Modifier.align(Alignment.BottomCenter).padding(12.dp), shape = CircleShape,
                color = Color.Black.copy(alpha = .72f), contentColor = Color.White) {
                Text(failed.ifBlank { "正在准备预览…" }, Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
internal fun rememberPreviewResource(
    api: YearlyApi, mediaId: Int, fileId: Int?, purpose: String, attempt: Int,
    enabled: Boolean = true, inTrash: Boolean = false,
): State<MediaResource?> = key(api.scope, mediaId, fileId, purpose, attempt, enabled, inTrash) {
    produceState<MediaResource?>(null) {
        if (enabled && fileId != null) {
            value = try {
                api.resource(mediaId, fileId, purpose, waitForReady = true, inTrash = inTrash).let { resource ->
                    if (resource.url == null && resource.message.isBlank()) resource.copy(message = "预览暂时不可用")
                    else resource
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                MediaResource(null, "failed", failure.message ?: "预览暂时不可用", "")
            }
        }
    }
}

@Composable
internal fun rememberPreviewImageRequest(
    api: YearlyApi, mediaId: Int, fileId: Int?, url: String, purpose: String, inTrash: Boolean = false,
): ImageRequest {
    val context = LocalContext.current
    val source = previewImageKey(api, mediaId, fileId, purpose)
    return remember(context, url, source, inTrash) {
        ImageRequest.Builder(context).data(url).apply {
            if (inTrash) {
                diskCachePolicy(coil.request.CachePolicy.DISABLED)
                memoryCachePolicy(coil.request.CachePolicy.DISABLED)
            } else {
                diskCacheKey(source)
                memoryCacheKey(source)
            }
        }.build()
    }
}

private fun previewImageKey(api: YearlyApi, mediaId: Int, fileId: Int?, purpose: String) =
    "${api.scope}|$mediaId|$fileId|$purpose"

@Composable
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal fun NativePlayer(
    url: String, rendered: Boolean, onFirstFrame: () -> Unit, onEnd: () -> Unit, onError: (String) -> Unit, controls: Boolean,
    loopVideo: Boolean, autoPlay: Boolean = true,
    startMs: Long = 0L,
) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val firstFrame by rememberUpdatedState(onFirstFrame)
    val currentEnd by rememberUpdatedState(onEnd)
    val currentError by rememberUpdatedState(onError)
    val player = remember(url, autoPlay, startMs, lifecycle, loopVideo) {
        ExoPlayer.Builder(context).build().apply {
            setMediaItem(MediaItem.fromUri(url), startMs.coerceAtLeast(0L))
            prepare()
            playWhenReady = autoPlay
        }
    }
    var wantsPlayback by remember(player) { mutableStateOf(player.playWhenReady) }
    DisposableEffect(player, lifecycle) {
        val loop = if (loopVideo) VideoLoop(player) else null
        val listener = object : Player.Listener {
            override fun onRenderedFirstFrame() { firstFrame() }
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                wantsPlayback = playWhenReady
            }
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (loop == null && playbackState == Player.STATE_ENDED) currentEnd()
            }
            override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
                currentError("视频播放失败，请重试。")
            }
        }
        player.addListener(listener)
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) player.pause() }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            loop?.close()
            player.removeListener(listener)
            player.release()
        }
    }
    // Media3 otherwise dims every short clip with its controls at each ending.
    val autoShow = !loopVideo || !wantsPlayback
    AndroidView(
        factory = {
            (android.view.LayoutInflater.from(it).inflate(R.layout.media_preview_player, android.widget.FrameLayout(it), false) as PlayerView).apply {
                controllerAutoShow = autoShow
                useController = controls && rendered
                this.player = player
                if (useController && !autoPlay) showController()
            }
        },
        update = {
            it.player = player
            it.useController = controls && rendered
            if (it.controllerAutoShow != autoShow) {
                it.controllerAutoShow = autoShow
                if (autoShow) it.showController()
            }
        },
        modifier = Modifier.fillMaxSize().graphicsLayer { alpha = if (rendered) 1f else 0f },
    )
}

suspend fun exportOriginals(context: Context, api: YearlyApi, memory: Memory, tree: Uri) =
    withContext(Dispatchers.IO) {
        val directory = requireNotNull(DocumentFile.fromTreeUri(context, tree))
        val staging = File(context.cacheDir, "exports").apply { mkdirs() }
        val temporaryFiles = mutableListOf<File>()
        val createdFiles = mutableListOf<DocumentFile>()
        try {
            for (file in memory.files) {
                val resource = api.resource(memory, file, "original")
                check(resource.url != null) { resource.message.ifBlank { "原件暂不可下载，请先解冻。" } }
                val url = resource.url.toHttpUrl()
                check(url.isHttps) { "下载地址必须使用 HTTPS" }
                val target = File(staging, "${memory.id}-${file.id}")
                temporaryFiles += target
                downloadVerified(api, file, url, target)
                val output =
                    requireNotNull(directory.createFile(file.mime, file.name)) { "无法在所选文件夹创建文件" }
                createdFiles += output
                context.contentResolver.openOutputStream(output.uri, "w")!!.use { sink ->
                    target.inputStream().use { it.copyTo(sink) }
                }
            }
        } catch (failure: Exception) {
            createdFiles.forEach { it.delete() }
            throw failure
        } finally {
            temporaryFiles.forEach { it.delete() }
        }
    }

@androidx.annotation.RequiresApi(29)
suspend fun exportToGallery(context: Context, api: YearlyApi, memory: Memory) =
    withContext(Dispatchers.IO) {
        val staging = File(context.cacheDir, "exports").apply { mkdirs() }
        val temporaryFiles = mutableListOf<File>()
        val pendingRows = mutableListOf<Uri>()
        try {
            for (file in memory.files) {
                val resource = api.resource(memory, file, "original")
                check(resource.url != null) { resource.message.ifBlank { "原件暂不可下载，请先解冻。" } }
                val url = resource.url.toHttpUrl()
                check(url.isHttps) { "下载地址必须使用 HTTPS" }
                val target = File(staging, "${memory.id}-${file.id}")
                temporaryFiles += target
                downloadVerified(api, file, url, target)
                val video = file.mime.startsWith("video/")
                val collection =
                    if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                val values =
                    ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                        put(MediaStore.MediaColumns.MIME_TYPE, file.mime)
                        put(
                            MediaStore.MediaColumns.RELATIVE_PATH,
                            if (video) "Movies/Yearly" else "Pictures/Yearly",
                        )
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                val uri =
                    requireNotNull(context.contentResolver.insert(collection, values)) {
                        "无法写入系统相册"
                    }
                pendingRows += uri
                context.contentResolver.openOutputStream(uri, "w")!!.use { sink ->
                    target.inputStream().use { it.copyTo(sink) }
                }
            }
            for (uri in pendingRows) {
                check(
                    context.contentResolver.update(
                        uri,
                        ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                        null,
                        null,
                    ) == 1
                ) {
                    "无法完成相册写入"
                }
            }
        } catch (failure: Exception) {
            pendingRows.forEach { context.contentResolver.delete(it, null, null) }
            throw failure
        } finally {
            temporaryFiles.forEach { it.delete() }
        }
    }

private fun downloadVerified(api: YearlyApi, file: MediaFile, url: okhttp3.HttpUrl, target: File) {
    api.client.newCall(Request.Builder().url(url).build()).execute().use { response ->
        check(response.isSuccessful) { "下载失败（${response.code}）" }
        response.body!!.byteStream().use { input ->
            target.outputStream().use { output -> input.copyTo(output, 1024 * 1024) }
        }
    }
    FileIntegrity.verify(target, file.size, file.sha256, file.crc64)
}

@Composable
private fun RowScope.PhotoAction(
    title: String, icon: ImageVector, label: String = title,
    tint: Color = Color.White, enabled: Boolean = true, action: () -> Unit,
) {
    val showTitle = LocalConfiguration.current.screenHeightDp >= 480 && LocalDensity.current.fontScale < 1.45f
    Column(Modifier.weight(1f).heightIn(min = 48.dp).clickable(enabled = enabled, role = Role.Button, onClick = action)
        .semantics { contentDescription = label },
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(icon, null, tint = tint)
        if (showTitle) Text(title, Modifier.clearAndSetSemantics { }, color = tint, style = MaterialTheme.typography.labelSmall, maxLines = 1)
    }
}
