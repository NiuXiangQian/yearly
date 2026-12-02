package family.yearly.app

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.documentfile.provider.DocumentFile
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request

@OptIn(
    androidx.compose.foundation.ExperimentalFoundationApi::class,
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
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val dataset = remember(initial.key, collection, model.memories) {
        (collection.takeIf { it.isNotEmpty() } ?: model.memories).filter { it.kind == "media" }
            .let { if (it.any { row -> row.id == initial.id }) it else listOf(initial) }
    }
    val pager =
        rememberPagerState(
            initialPage = dataset.indexOfFirst { it.id == initial.id }.coerceAtLeast(0)
        ) {
            dataset.size
        }
    val memory = dataset[pager.currentPage.coerceIn(dataset.indices)]
    val detailsScroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    val nearEdge = pager.settledPage >= dataset.lastIndex - 1
    val fromTimeline = collection.isEmpty() && model.memories.any { it.kind == "media" && it.id == initial.id }
    LaunchedEffect(nearEdge, model.nextCursor, fromTimeline) {
        if (nearEdge && fromTimeline && dataset.size > 1 && model.nextCursor != null) model.load(more = true)
    }
    LaunchedEffect(memory.id) { detailsScroll.scrollTo(0) }
    val capture = memory.raw.captureDateLabel()
    var zoomed by remember(memory.id) { mutableStateOf(false) }

    var menu by remember { mutableStateOf(false) }
    var trash by remember { mutableStateOf(false) }
    var restore by remember { mutableStateOf<MediaFile?>(null) }
    var reorder by remember { mutableStateOf(false) }
    val directoryPicker =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
            if (uri != null) model.run { exportOriginals(context, model.api, memory, uri) }
        }
    Column(Modifier.fillMaxSize().background(Color.Black)) {
        Surface(color = MaterialTheme.colorScheme.background) {
            Column {
                PageBar(
                    memory.label,
                    close,
                    closeLabel = "关闭",
                    color = Color.Black,
                    foreground = Color.White,
                    actions = {
                        if (account?.canEdit(memory.raw) == true) {
                            IconButton({ navigate(Destination("media-edit", memory)) }) {
                                Icon(Icons.Outlined.Edit, "编辑影像")
                            }
                            if (!memory.sharingLocked) IconButton({ navigate(Destination("shares", ids = setOf(memory.id))) }) {
                                Icon(Icons.Outlined.Share, "分享这张影像")
                            }
                        }
                        Box {
                            IconButton({ menu = true }, enabled = !model.busy) {
                                Icon(Icons.Outlined.MoreVert, "影像操作")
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
                                if (account?.canEdit(memory.raw) == true) {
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
                                DropdownMenuItem(
                                    { Text("定位到时间线日期") },
                                    {
                                        menu = false
                                        locate(memory)
                                    },
                                )
                            }
                        }
                    },
                )
            }
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
        val viewport = maxHeight
        val density = LocalDensity.current
        val travel = with(density) { (viewport * .64f).roundToPx() }
        Column(Modifier.fillMaxSize().verticalScroll(detailsScroll, enabled = !zoomed)) {
            val offset = detailsScroll.value.coerceAtMost(travel)
            Box(Modifier.fillMaxWidth().height(viewport)) {
                HorizontalPager(
                    pager,
                    Modifier.fillMaxWidth().height(viewport - with(density) { offset.toDp() })
                        .graphicsLayer { translationY = offset.toFloat() }.clipToBounds(),
                    beyondBoundsPageCount = 1,
                    userScrollEnabled = !zoomed,
                    key = { dataset[it].id },
                ) { index ->
                    val active = pager.settledPage == index
                    MediaCanvas(model.api, dataset[index], active) { if (active) zoomed = it }
                }
            }
            if (detailsScroll.value > 0) {
                CaptureDetails(
                    model.api, memory,
                    Modifier.fillMaxWidth().heightIn(min = viewport * .64f),
                    edit = if (account?.canEdit(memory.raw) == true) ({ navigate(Destination("media-edit", memory)) }) else null,
                )
            } else {
                Spacer(Modifier.height(viewport * .64f))
            }
        }
        Surface(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
            color = Color.Black.copy(alpha = .88f),
            contentColor = Color.White,
        ) {
            val position = memory.raw.optJSONObject("media_position")
            Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage - 1) } }, enabled = pager.currentPage > 0) {
                    Icon(Icons.Outlined.ChevronLeft, "上一项影像", tint = Color.White.copy(alpha = if (pager.currentPage > 0) 1f else .38f))
                }
                TextButton({
                    scope.launch { detailsScroll.animateScrollTo(if (detailsScroll.value > 20) 0 else travel) }
                }, Modifier.weight(1f).heightIn(min = 48.dp), enabled = !zoomed,
                    colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) {
                    Icon(Icons.Outlined.Info, "影像信息", Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(capture, textAlign = TextAlign.Center, style = MaterialTheme.typography.labelLarge)
                        Text(
                            if (position == null) "${pager.currentPage + 1} / ${dataset.size}"
                            else "当天 ${position.optInt("day_index")} / ${position.optInt("day_total")}  ·  全部 ${position.optInt("index")} / ${position.optInt("total")}",
                            color = Color.White.copy(alpha = .75f), style = MaterialTheme.typography.labelSmall, textAlign = TextAlign.Center,
                        )
                    }
                }
                IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage + 1) } }, enabled = pager.currentPage < dataset.lastIndex) {
                    Icon(Icons.Outlined.ChevronRight, "下一项影像",
                        tint = Color.White.copy(alpha = if (pager.currentPage < dataset.lastIndex) 1f else .38f))
                }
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

private fun org.json.JSONObject.captureDateLabel(): String =
    if (optBoolean("time_unknown")) "拍摄时间未知"
    else text("corrected_taken_at_local").ifEmpty { text("taken_at_local") }
        .take(16).replace('T', ' ').ifEmpty { "拍摄时间未知" }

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
    var showOriginalFacts by remember(memory.id) { mutableStateOf(false) }
    var showLocation by remember(memory.id) { mutableStateOf(false) }
    val hasLocation = !row.isNull("latitude") && !row.isNull("longitude")
    Column(modifier.padding(horizontal = 12.dp).padding(bottom = 64.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (row.text("remark").isNotBlank()) Surface(shape = MaterialTheme.shapes.medium) {
            Text(row.text("remark"), Modifier.fillMaxWidth().padding(16.dp))
        }
        Surface(shape = MaterialTheme.shapes.medium) {
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(row.captureDateLabel(), style = MaterialTheme.typography.titleMedium)
                        if (row.captureDateLabel() == "拍摄时间未知" && current.day != "日期未知")
                            Text("归档日期 · ${current.day}", style = MaterialTheme.typography.bodySmall)
                        file?.let { SelectionContainer { Text(it.name, style = MaterialTheme.typography.bodySmall) } }
                    }
                    if (edit != null) TextButton(edit) { Text("编辑") }
                }
                HorizontalDivider()
                if (camera.isNotBlank()) Text(camera)
                tag("LensModel", "com.apple.quicktime.camera.lens_model")?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                val facts = listOfNotNull(
                    typeLabel(current.type).takeIf(String::isNotBlank),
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
                if (row.text("owner_name").isNotBlank()) Text("上传人 · ${row.text("owner_name")}", style = MaterialTheme.typography.bodySmall)
                if (hasLocation) TextButton({ showLocation = true }) {
                    Icon(Icons.Outlined.LocationOn, null)
                    Spacer(Modifier.width(6.dp))
                    Text(location.ifBlank { "查看拍摄位置" })
                } else if (location.isNotBlank()) Text(location, style = MaterialTheme.typography.bodySmall)
                if (current.files.isNotEmpty()) {
                    TextButton({ showOriginalFacts = !showOriginalFacts }) { Text(if (showOriginalFacts) "收起原件信息" else "原件与校验值") }
                    if (showOriginalFacts) SelectionContainer {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            current.files.forEach { resource ->
                                Text(resource.name, style = MaterialTheme.typography.bodySmall)
                                Text("${resource.mime} · ${byteLabel(resource.size)}", style = MaterialTheme.typography.bodySmall)
                                Text("SHA-256 ${resource.sha256}\nCRC64 ${resource.crc64}", style = MaterialTheme.typography.labelSmall)
                            }
                        }
                    }
                }
                if (error.isNotEmpty()) {
                    Text(error, color = MaterialTheme.colorScheme.error)
                    TextButton({ attempt++ }) { Text("重试详情") }
                } else if (detail == null) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
        }
    }
    if (showLocation && hasLocation) {
        val lat = row.getDouble("latitude")
        val lon = row.getDouble("longitude")
        val point = remember(lat, lon) {
            PhotoMapGroup(json("id" to "capture", "latitude" to lat, "longitude" to lon, "count" to 1, "name" to location))
        }
        val bounds = remember(lat, lon) { json("south" to lat, "north" to lat, "west" to lon, "east" to lon) }
        MotionBottomSheet(onDismissRequest = { showLocation = false }) { dismiss ->
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(location.ifBlank { "拍摄位置" }, style = MaterialTheme.typography.titleLarge)
                PhotoMapCanvas(listOf(point), bounds) {}
                SelectionContainer { Text("%.5f, %.5f".format(lat, lon)) }
                Button({ dismiss {} }, Modifier.fillMaxWidth()) { Text("完成") }
            }
        }
    }

}

@Composable
private fun MediaCanvas(api: YearlyApi, memory: Memory, active: Boolean, onZoom: (Boolean) -> Unit) {
    val moving = memory.type == "video" || memory.type == "live_photo"
    var play by remember(memory.id, active) { mutableStateOf(moving && active) }
    var restart by remember(memory.id) { mutableIntStateOf(0) }
    var retryImage by remember(memory.id) { mutableIntStateOf(0) }
    var playbackError by remember(memory.id, active) { mutableStateOf("") }
    var zoom by remember(memory.id, active) { mutableFloatStateOf(1f) }
    var offset by remember(memory.id, active) { mutableStateOf(androidx.compose.ui.geometry.Offset.Zero) }
    val file = memory.primary
    val stillPurpose = if (memory.type == "video") "thumbnail" else "preview"
    val thumbnail by produceState<MediaResource?>(null, memory.id, api.scope, retryImage) {
        value = null
        if (file != null) value = loadPreview(api, memory, file, "thumbnail")
    }
    val preview by produceState<MediaResource?>(null, memory.id, api.scope, retryImage, active) {
        if (active && file != null && stillPurpose == "preview") value = loadPreview(api, memory, file, stillPurpose)
    }
    val still = preview?.takeIf { it.url != null } ?: thumbnail
    val motionFile = if (memory.type == "live_photo") memory.motion else file
    val motion by produceState<MediaResource?>(null, memory.id, active, play, restart) {
        value = null
        if (moving && active && play && motionFile != null)
            value = loadPreview(api, memory, motionFile, "preview")
    }
    val videoUrl = motion?.url
    val failed = playbackError.ifEmpty { motion?.takeIf { it.url == null }?.message.orEmpty() }
    val context = LocalContext.current
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        val source = still?.url
        if (source != null) {
            val purpose = if (preview?.url != null) "preview" else "thumbnail"
            AsyncImage(
                coil.request.ImageRequest.Builder(context).data(source)
                    .diskCacheKey("${api.scope}|${memory.id}|${file?.id}|$purpose")
                    .placeholderMemoryCacheKey("${api.scope}|${memory.id}|${file?.id}|thumbnail")
                    .memoryCacheKey("${api.scope}|${memory.id}|${file?.id}|$purpose")
                    .build(),
                memory.label,
                Modifier.fillMaxSize()
                    .pointerInput(memory.id, active) {
                        awaitEachGesture {
                            awaitFirstDown(requireUnconsumed = false)
                            do {
                                val event = awaitPointerEvent()
                                if (event.changes.count { it.pressed } >= 2 || zoom > 1f) {
                                    zoom = (zoom * event.calculateZoom()).coerceIn(1f, 6f)
                                    offset = if (zoom <= 1f) androidx.compose.ui.geometry.Offset.Zero else offset + event.calculatePan()
                                    onZoom(zoom > 1f)
                                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                                }
                            } while (event.changes.any { it.pressed })
                        }
                    }
                    .pointerInput(memory.id, active) {
                        detectTapGestures(onDoubleTap = {
                            zoom = if (zoom > 1f) 1f else 2f
                            onZoom(zoom > 1f)
                            offset = androidx.compose.ui.geometry.Offset.Zero
                        })
                    }
                    .graphicsLayer {
                        scaleX = zoom
                        scaleY = zoom
                        translationX = offset.x
                        translationY = offset.y
                    },
                contentScale = ContentScale.Fit,
            )
        } else if (file != null && (thumbnail == null || (active && stillPurpose == "preview" && preview == null))) {
            CircularProgressIndicator(Modifier.size(26.dp), color = Color.White, strokeWidth = 2.dp)
        } else if (!moving) {
            TextButton({ retryImage++ }, colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) { Text("重试预览") }
        }
        if (play && active && videoUrl != null) key(memory.id, restart, videoUrl) {
            NativePlayer(videoUrl, onEnd = { play = false }, onError = { playbackError = it; play = false },
                controls = memory.type == "video")
        }
        val replay: () -> Unit = { playbackError = ""; play = true; restart++ }
        if (active && memory.type == "video" && (!play || failed.isNotEmpty())) {
            FilledIconButton(replay, Modifier.size(60.dp)) { Icon(Icons.Outlined.PlayArrow, "播放视频", Modifier.size(32.dp)) }
        }
        if (active && memory.type == "live_photo") {
            TextButton(replay, Modifier.align(Alignment.TopStart), colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) {
                Icon(Icons.Outlined.MotionPhotosOn, null, Modifier.size(18.dp))
                Spacer(Modifier.width(5.dp))
                Text("LIVE")
            }
        }
        if (active && moving && play && motion == null && source != null)
            CircularProgressIndicator(Modifier.size(26.dp), color = Color.White, strokeWidth = 2.dp)
        if (active && failed.isNotBlank()) Text(failed, Modifier.align(Alignment.BottomCenter).padding(16.dp), color = Color.White)
    }
}

private suspend fun loadPreview(api: YearlyApi, memory: Memory, file: MediaFile, purpose: String): MediaResource =
    try {
        api.resource(memory, file, purpose, waitForReady = true)
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (failure: Exception) {
        MediaResource(null, "failed", failure.message ?: "预览暂时不可用", "")
    }

@Composable
private fun NativePlayer(url: String, onEnd: () -> Unit, onError: (String) -> Unit, controls: Boolean) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val currentEnd by rememberUpdatedState(onEnd)
    val currentError by rememberUpdatedState(onError)
    var rendered by remember(url) { mutableStateOf(false) }
    val player = remember(url) {
        ExoPlayer.Builder(context).build().apply {
            setMediaItem(MediaItem.fromUri(url))
            prepare()
            playWhenReady = true
        }
    }
    DisposableEffect(player, lifecycle) {
        val listener = object : Player.Listener {
            override fun onRenderedFirstFrame() { rendered = true }
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_ENDED) currentEnd()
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
            player.removeListener(listener)
            player.release()
        }
    }
    AndroidView(
        factory = {
            (android.view.LayoutInflater.from(it).inflate(R.layout.media_preview_player, android.widget.FrameLayout(it), false) as PlayerView).apply {
                this.player = player
                useController = controls
            }
        },
        update = { it.player = player; it.useController = controls && rendered },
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
