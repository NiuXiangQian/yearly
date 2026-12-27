package family.yearly.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.CancellationSignal
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import java.io.Serializable
import java.time.LocalDate
import kotlin.coroutines.resume
import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.ln
import kotlin.math.log2
import kotlin.math.roundToInt
import kotlin.math.sinh
import kotlin.math.tan
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

internal data class PhotoMapGroup(val raw: JSONObject) {
    val id = raw.getString("id")
    val count = raw.getInt("count")
    val latitude = raw.getDouble("latitude")
    val longitude = raw.getDouble("longitude")
    val title = raw.text("name").ifBlank { "附近影像" }
    val cover = raw.objects("covers").firstOrNull()
}

data class MapPreview(val path: String, val page: Int, val total: Int)

// Keep WGS-84 values at MapLibre precision until projecting to screen pixels.
// Adding 540 in Float used to erase nearby east/west offsets at street zoom.
private fun wrapLongitude(value: Double): Double {
    val angle = value % 360.0
    return when {
        angle >= 180.0 -> angle - 360.0
        angle < -180.0 -> angle + 360.0
        else -> angle
    }
}
private fun mercatorY(latitude: Double): Double =
    Math.toDegrees(ln(tan(Math.PI / 4 + Math.toRadians(latitude.coerceIn(-85.05112878, 85.05112878)) / 2)))
private fun latitudeAt(y: Double): Double = Math.toDegrees(atan(sinh(Math.toRadians(y))))

internal data class MapBounds(val south: Double, val west: Double, val north: Double, val east: Double) : Serializable {
    val longitudeSpan get() = if (east >= west) east - west else east - west + 360.0
    val query get() = listOf("south" to south.toString(), "west" to west.toString(), "north" to north.toString(), "east" to east.toString())

    companion object {
        fun read(value: JSONObject?) = value?.let {
            MapBounds(it.getDouble("south"), it.getDouble("west"), it.getDouble("north"), it.getDouble("east"))
        }
    }
}

internal data class MapCamera(
    val latitude: Double = 20.0, val longitude: Double = 0.0, val width: Double = 360.0,
) : Serializable {
    fun project(lat: Double, lon: Double, pixels: Float, height: Float): Offset {
        val scale = pixels / width
        return Offset((pixels / 2 + wrapLongitude(lon - longitude) * scale).toFloat(),
            (height / 2 - (mercatorY(lat) - mercatorY(latitude)) * scale).toFloat())
    }

    fun bounds(aspect: Float): MapBounds {
        val latitudeSpan = width * aspect / 2
        val half = width / 2
        val y = mercatorY(latitude)
        return MapBounds(if (y - latitudeSpan <= -180) -90.0 else latitudeAt(y - latitudeSpan),
            if (width == 360.0) -180.0 else wrapLongitude(longitude - half),
            if (y + latitudeSpan >= 180) 90.0 else latitudeAt(y + latitudeSpan),
            if (width == 360.0) 180.0 else wrapLongitude(longitude + half))
    }

    companion object {
        fun fit(bounds: MapBounds?, aspect: Float): MapCamera {
            if (bounds == null) return MapCamera()
            val span = bounds.longitudeSpan
            val south = mercatorY(bounds.south)
            val north = mercatorY(bounds.north)
            return MapCamera(
                latitudeAt((north + south) / 2),
                wrapLongitude(bounds.west + span / 2),
                (maxOf(span, (north - south) / aspect) * 1.6).coerceIn(.035, 360.0),
            )
        }
    }
}

private data class MapScope(val camera: MapCamera? = null, val level: String? = null) : Serializable
private data class MapSelection(
    val id: String, val title: String, val bounds: MapBounds, val nextLevel: String, val level: String, val viewport: MapBounds?,
) : Serializable {
    val query get() = viewport?.query.orEmpty() + listOf("group" to id, "level" to level)
}

@Composable
fun PhotoMapScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    val account by model.api.account.collectAsStateWithLifecycle()
    var filter by rememberSaveable {
        mutableStateOf(model.filter.copy(batch = "", year = null, anchor = "", anchorMedia = null, byUpload = false, ascending = false))
    }
    val filters = remember(filter) {
        buildList {
            filter.uploader?.let { add("owner_id" to it.toString()) }
            filter.restriction?.let { add("restriction" to it.parameter) }
            if (filter.type.isNotBlank()) add("media_type" to filter.type)
            filter.people.sorted().forEach { add("child_id" to it.toString()) }
            if (filter.start.isNotBlank()) add("start" to filter.start)
            if (filter.end.isNotBlank()) add("end" to LocalDate.parse(filter.end).plusDays(1).toString())
        }
    }
    var scope by rememberSaveable { mutableStateOf(MapScope()) }
    var trail by rememberSaveable { mutableStateOf(arrayListOf<MapScope>()) }
    var selection by rememberSaveable { mutableStateOf<MapSelection?>(null) }
    var mediaPanel by rememberSaveable { mutableStateOf(false) }
    var unlocated by rememberSaveable { mutableStateOf(false) }
    var tray by rememberSaveable { mutableIntStateOf(1) }
    var aspect by rememberSaveable { mutableFloatStateOf(.9f) }
    var filtering by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    var summary by remember { mutableStateOf<JSONObject?>(null) }
    var summaryPath by remember { mutableStateOf("") }
    var overview by rememberSaveable { mutableStateOf<MapBounds?>(null) }
    var missing by remember { mutableStateOf<Int?>(null) }
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(true) }
    var positionBusy by remember { mutableStateOf(false) }
    var positionError by remember { mutableStateOf(false) }
    var pendingMarker by remember { mutableStateOf<MapSelection?>(null) }
    val context = LocalContext.current
    val jobs = rememberCoroutineScope()
    val camera = scope.camera ?: MapCamera.fit(overview, aspect)
    val viewport = scope.camera?.bounds(aspect)
    val viewportQuery = viewport?.query.orEmpty()
    val request = YearlyApi.query("/media/map", filters + viewportQuery +
        listOfNotNull(scope.level?.let { "level" to it }) + listOf("include_covers" to "true"))
    LaunchedEffect(request, refresh, model.revision) {
        busy = true
        error = ""
        try {
            if (viewport != null) delay(250)
            val path = if (viewport != null && missing == null) "$request&include_unlocated=true" else request
            val result = model.api.getObject(path, refresh = true)
            summary = result
            summaryPath = request
            if (viewport == null) overview = MapBounds.read(result.optJSONObject("bounds"))
            if (!result.isNull("unlocated_total")) missing = result.optInt("unlocated_total")
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "地图影像读取失败"
        } finally {
            busy = false
        }
    }
    val data = summary.takeIf { summaryPath == request }
    val groups = remember(data) { data?.objects("groups")?.map(::PhotoMapGroup).orEmpty() }
    val galleryQuery = filters + if (unlocated) listOf("scope" to "unlocated")
        else listOf("scope" to "map") + (selection?.query ?: viewportQuery)
    val galleryPath = YearlyApi.query("/media/map/items", galleryQuery)
    fun reset() {
        scope = MapScope()
        trail = arrayListOf()
        selection = null
        unlocated = false
        mediaPanel = false
        tray = 1
        pendingMarker = null
    }
    fun applyFilters(next: TimelineFilter) {
        if (filter == next) return
        filter = next
        summary = null
        missing = null
        overview = null
        reset()
    }
    fun upstream() {
        scope = trail.last()
        trail = ArrayList(trail.dropLast(1))
        selection = null
        unlocated = false
        mediaPanel = false
        tray = 1
    }
    fun select(group: MapSelection) {
        selection = group
        unlocated = false
        mediaPanel = true
        if (tray == 0) tray = 1
    }
    fun choose(group: PhotoMapGroup, marker: Boolean) {
        val level = data?.text("level") ?: return
        val bounds = MapBounds.read(group.raw.optJSONObject("bounds")) ?: return
        val selected = MapSelection(group.id, group.title, bounds, group.raw.text("next_level"), level, viewport)
        if (marker && group.cover != null) pendingMarker = selected else select(selected)
    }
    LaunchedEffect(pendingMarker) {
        val marker = pendingMarker ?: return@LaunchedEffect
        val path = YearlyApi.query("/media/map/items", filters + listOf("scope" to "map") + marker.query)
        try {
            val page = model.api.getObject("$path&page=1", refresh = true)
            val memories = page.objects("items").map(::Memory)
            val first = memories.firstOrNull()
            if (first == null) select(marker)
            else navigate(Destination("media", first, collection = memories, mapPreview = MapPreview(path, 1, page.getInt("total"))))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            select(marker)
        }
        pendingMarker = null
    }
    fun locate() {
        positionBusy = true
        jobs.launch {
            val location = readMapLocation(context)
            positionBusy = false
            if (location == null) positionError = true
            else {
                val width = if (location.accuracy > 800) .36 else .045
                scope = MapScope(MapCamera(location.latitude, location.longitude, width))
                selection = null
                unlocated = false
                mediaPanel = false
                tray = 0
            }
        }
    }
    val coarse = Manifest.permission.ACCESS_COARSE_LOCATION
    val fine = Manifest.permission.ACCESS_FINE_LOCATION
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (it[coarse] == true || it[fine] == true) locate() else positionError = true
    }
    BackHandler(unlocated || selection != null || trail.isNotEmpty()) {
        when {
            unlocated -> unlocated = false
            selection != null -> { selection = null; mediaPanel = false }
            else -> upstream()
        }
    }
    val density = androidx.compose.ui.platform.LocalDensity.current
    Column(Modifier.fillMaxSize()) {
        CompactPageBar("照片地图", close, closeText = true, compactTitle = density.fontScale >= 1.3f, actions = {
            if (filters.isNotEmpty()) {
                TextButton({ applyFilters(filter.cleared()) }) { Text("清空筛选") }
                IconButton({ filtering = true }) { Icon(Icons.Outlined.FilterAlt, "筛选") }
            } else {
                TextButton({ filtering = true }) { Text("筛选") }
            }
        })
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val wide = maxWidth > maxHeight * 1.3f
            val available = if (wide) maxWidth else maxHeight
            val compact = if (wide) 124.dp.coerceAtMost(available * .28f) else 60.dp.coerceAtMost(available * .20f)
            val expanded = available * if (wide) .58f else .73f
            val resting = when (tray) {
                0 -> compact
                2 -> expanded
                else -> available * if (wide) .42f else .49f
            }
            var drag by remember { mutableFloatStateOf(0f) }
            val extent by animateDpAsState(resting, tween(230), label = "map tray")
            val drawnExtent = (extent - with(density) { drag.toDp() }).coerceIn(compact, expanded)
            val map: @Composable (Modifier) -> Unit = { modifier ->
                Box(modifier.onSizeChanged { if (it.width > 0 && it.height > 0) aspect = it.height.toFloat() / it.width }) {
                    MapSurface(model.api, groups, camera, { next ->
                        scope = MapScope(next)
                        pendingMarker = null
                        tray = 0
                    }, { choose(it, marker = true) }, Modifier.fillMaxSize(), selection?.id)
                    Column(Modifier.align(Alignment.TopEnd).padding(10.dp), horizontalAlignment = Alignment.End,
                        verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            if (trail.isNotEmpty()) Surface(shape = MaterialTheme.shapes.small, shadowElevation = 2.dp) {
                                TextButton(::upstream) { Text("返回上一级") }
                            }
                            if (viewport != null) Surface(shape = MaterialTheme.shapes.small, shadowElevation = 2.dp) {
                                TextButton(::reset) { Text("显示全部") }
                            }
                        }
                        Surface(shape = MaterialTheme.shapes.small, shadowElevation = 2.dp) {
                            IconButton({
                                if (ContextCompat.checkSelfPermission(context, coarse) == PackageManager.PERMISSION_GRANTED) locate()
                                else permission.launch(arrayOf(fine, coarse))
                            }, enabled = !positionBusy, modifier = Modifier.size(44.dp)) {
                                if (positionBusy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                                else Icon(Icons.Outlined.MyLocation, "当前位置", tint = MaterialTheme.colorScheme.primary)
                            }
                        }
                    }
                    if (busy || pendingMarker != null) CircularProgressIndicator(Modifier.align(Alignment.TopStart).padding(14.dp).size(24.dp))
                    if (error.isNotBlank()) {
                        Surface(Modifier.align(Alignment.BottomCenter).padding(10.dp), shape = MaterialTheme.shapes.small) {
                            Column(Modifier.padding(horizontal = 10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                                Text(error, style = MaterialTheme.typography.bodySmall)
                                TextButton({ refresh++ }) { Text("重试地图") }
                            }
                        }
                    }
                }
            }
            val browse: @Composable (Modifier) -> Unit = { modifier ->
                Surface(modifier, shape = RoundedCornerShape(topStart = 16.dp, topEnd = if (wide) 0.dp else 16.dp)) {
                    Column {
                        val handle = Modifier.draggable(
                            orientation = if (wide) Orientation.Horizontal else Orientation.Vertical,
                            state = rememberDraggableState { drag += it },
                            onDragStopped = {
                                val displacement = if (abs(drag) > 20f) drag else it / 12f
                                if (abs(displacement) > 30f) tray = (tray + if (displacement < 0) 1 else -1).coerceIn(0, 2)
                                drag = 0f
                            },
                        )
                        if (tray == 0) {
                            TextButton({ tray = 1 }, handle.fillMaxSize()) {
                                Icon(if (wide) Icons.Outlined.ChevronLeft else Icons.Outlined.ExpandLess, null, Modifier.size(18.dp))
                                Spacer(Modifier.width(5.dp))
                                Text(if (mediaPanel) "查看影像" else "查看地点")
                            }
                        } else {
                            IconButton({ tray = 0 }, handle.fillMaxWidth().height(36.dp)) {
                                Icon(if (wide) Icons.Outlined.ChevronRight else Icons.Outlined.ExpandMore, "收起地点和影像", Modifier.size(19.dp))
                            }
                            MapPanelTabs(mediaPanel) { mediaPanel = it; if (!it) unlocated = false }
                            HorizontalDivider()
                            if (!mediaPanel) {
                                LazyColumn(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp)) {
                                    item {
                                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                            Text(if (viewport == null) "全部地点" else "当前范围地点",
                                                Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                                            missing?.let {
                                                TextButton({ selection = null; unlocated = true; mediaPanel = true }) { Text("无坐标 $it") }
                                            }
                                        }
                                        if (groups.isEmpty() && !busy && error.isBlank())
                                            Text(if (viewport == null) "筛选范围内没有带坐标的影像。" else "当前地图范围没有影像。",
                                                Modifier.padding(vertical = 10.dp), color = MaterialTheme.colorScheme.onSurfaceVariant,
                                                style = MaterialTheme.typography.bodyMedium)
                                    }
                                    items(groups, key = { it.id }) { group ->
                                        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable { choose(group, marker = false) },
                                            horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
                                            Icon(Icons.Outlined.LocationOn, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                                            Text(group.title, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                                            Text("${group.count} 项", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                            Icon(Icons.Outlined.ChevronRight, null, Modifier.size(17.dp))
                                        }
                                        HorizontalDivider()
                                    }
                                }
                            } else {
                                val pages = remember(galleryPath) { NetworkPages() }
                                LaunchedEffect(pages, pages.page, pages.retry, model.revision) {
                                    if (scope.camera != null && selection == null && !unlocated) delay(250)
                                    pages.load { model.api.getObject("$galleryPath&page=${pages.page}", refresh = true) }
                                }
                                val rows = remember(pages.rows) { pages.rows.map(::Memory) }
                                LazyVerticalGrid(GridCells.Adaptive(82.dp), contentPadding = PaddingValues(16.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                    item(span = { GridItemSpan(maxLineSpan) }) {
                                        Column {
                                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                                Column(Modifier.weight(1f)) {
                                                    val title = if (unlocated) "无坐标影像" else selection?.title
                                                        ?: if (viewport == null) "地图影像" else "当前范围影像"
                                                    Text(title, style = MaterialTheme.typography.titleMedium)
                                                    if (pages.total > 0) Text("${pages.total} 项影像", style = MaterialTheme.typography.bodySmall,
                                                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                                                }
                                                TextButton({
                                                    if (unlocated) unlocated = false
                                                    else tray = if (tray == 2) 1 else 2
                                                }) { Text(if (unlocated) "返回地图影像" else if (tray == 2) "收起影像" else "展开影像") }
                                            }
                                            selection?.let { group ->
                                                Row(verticalAlignment = Alignment.CenterVertically) {
                                                    if (group.level != "local" && group.nextLevel.isNotBlank()) {
                                                        Button({
                                                            trail = ArrayList(trail + scope)
                                                            scope = MapScope(MapCamera.fit(group.bounds, aspect), group.nextLevel)
                                                            selection = null
                                                            mediaPanel = false
                                                            tray = 0
                                                        }, contentPadding = PaddingValues(horizontal = 10.dp)) { Text("放大看地点") }
                                                    }
                                                    TextButton({ selection = null }) { Text("查看当前范围") }
                                                }
                                            }
                                        }
                                    }
                                    items(rows, key = { it.id }) { memory ->
                                        MapMediaTile(model.api, memory) {
                                            navigate(Destination("media", memory, collection = rows,
                                                mapPreview = MapPreview(galleryPath, pages.loadedPage, pages.total)))
                                        }
                                    }
                                    item(span = { GridItemSpan(maxLineSpan) }) {
                                        pages.Footer(if (unlocated) "筛选范围内的影像都有坐标。" else "此范围内没有影像。", "加载更多")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if (wide) Row(Modifier.fillMaxSize()) {
                map(Modifier.weight(1f).fillMaxHeight())
                browse(Modifier.width(drawnExtent).fillMaxHeight())
            } else Column(Modifier.fillMaxSize()) {
                map(Modifier.weight(1f).fillMaxWidth())
                browse(Modifier.height(drawnExtent).fillMaxWidth())
            }
        }
    }
    if (filtering) FilterSheet(model, account?.admin == true, initial = filter, map = true, apply = ::applyFilters) {
        filtering = false
    }
    if (positionError) AlertDialog(
        onDismissRequest = { positionError = false },
        title = { Text("当前位置") },
        text = { Text("暂时无法获取当前位置。请检查系统定位和 Yearly 的位置权限后重试。") },
        confirmButton = { TextButton({ positionError = false }) { Text("好") } },
    )
}

@Composable
private fun MapPanelTabs(media: Boolean, select: (Boolean) -> Unit) {
    val colors = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 8.dp)
        .clip(RoundedCornerShape(9.dp)).background(colors.surfaceVariant).selectableGroup().padding(3.dp)) {
        listOf(false to "地点", true to "影像").forEach { (isMedia, title) ->
            Box(Modifier.weight(1f).heightIn(min = 42.dp).clip(RoundedCornerShape(7.dp))
                .background(if (media == isMedia) colors.surface else colors.surfaceVariant)
                .selectable(media == isMedia) { select(isMedia) }, contentAlignment = Alignment.Center) {
                Text(title, style = MaterialTheme.typography.labelLarge,
                    color = if (media == isMedia) colors.onSurface else colors.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun MapMediaTile(api: YearlyApi, memory: Memory, open: () -> Unit) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable(onClick = open),
        verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Box {
            PreviewImage(api, memory, Modifier.fillMaxWidth().aspectRatio(1.25f).clip(RoundedCornerShape(10.dp)),
                contentScale = ContentScale.Fit, backdrop = thumbnailBackdrop())
            if (memory.sharingLocked) Icon(Icons.Outlined.Lock, "禁止外链分享",
                Modifier.align(Alignment.TopEnd).padding(5.dp).size(21.dp)
                    .background(MaterialTheme.colorScheme.surface, CircleShape).padding(4.dp))
        }
        Text(memory.label, style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(memory.day, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        val place = memory.raw.text("location_name")
        if (place.isNotEmpty()) Text(place, style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun PhotoMapCanvas(
    groups: List<PhotoMapGroup>,
    bounds: JSONObject?,
    modifier: Modifier = Modifier.height(260.dp),
    interactive: Boolean = true,
    select: (PhotoMapGroup) -> Unit,
) {
    val fit = remember(bounds) { MapCamera.fit(MapBounds.read(bounds), .7f) }
    var camera by remember(fit) { mutableStateOf(fit) }
    Box(modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium)) {
        MapSurface(null, groups, camera, { camera = it }, select, Modifier.fillMaxSize(), interactive = interactive)
        if (interactive) Surface(Modifier.align(Alignment.TopEnd).padding(8.dp), shape = MaterialTheme.shapes.small) {
            IconButton({ camera = fit }) { Icon(Icons.Outlined.CenterFocusStrong, "重置地图范围") }
        }
    }
}

@Composable
private fun MapSurface(
    api: YearlyApi?, groups: List<PhotoMapGroup>, camera: MapCamera, move: (MapCamera) -> Unit,
    select: (PhotoMapGroup) -> Unit, modifier: Modifier, selected: String? = null, interactive: Boolean = true,
) {
    val context = LocalContext.current
    val outlines by produceState<Pair<Path, Path>?>(null) {
        value = withContext(Dispatchers.IO) {
            val map = context.assets.open("world-map.json").bufferedReader().use { JSONObject(it.readText()) }
            fun JSONArray.toPath() = Path().apply {
                for (index in 0 until length()) {
                    val ring = getJSONArray(index)
                    moveTo(ring.getInt(0) / 100f, -mercatorY(ring.getInt(1) / 100.0).toFloat())
                    for (i in 2 until ring.length() step 2) lineTo(ring.getInt(i) / 100f, -mercatorY(ring.getInt(i + 1) / 100.0).toFloat())
                    close()
                }
            }
            map.getJSONArray("countries").toPath() to map.getJSONArray("regions").toPath()
        }
    }
    val latestCamera by rememberUpdatedState(camera)
    val latestMove by rememberUpdatedState(move)
    val latestSelect by rememberUpdatedState(select)
    val colors = MaterialTheme.colorScheme
    val water = androidx.compose.ui.graphics.lerp(colors.background, colors.primary, .15f)
    val gestures = if (interactive) Modifier.pointerInput(Unit) {
            detectTransformGestures { pivot, pan, zoom, _ ->
                val current = latestCamera
                val width = (current.width / zoom).coerceIn(.022, 360.0)
                val delta = (current.width - width) / size.width
                val degrees = width / size.width
                latestMove(MapCamera(
                    latitudeAt((mercatorY(current.latitude) - (pivot.y - size.height / 2f) * delta + pan.y * degrees).coerceIn(-180.0, 180.0)),
                    wrapLongitude(current.longitude + (pivot.x - size.width / 2f) * delta - pan.x * degrees), width,
                ))
            }
        }.pointerInput(Unit) {
            detectTapGestures(onDoubleTap = {
                latestMove(latestCamera.copy(width = (latestCamera.width * .5).coerceAtLeast(.022)))
            })
        } else Modifier
    BoxWithConstraints(modifier.clip(RoundedCornerShape(0.dp)).background(water)
        .semantics { contentDescription = "拍摄地点地图" }.then(gestures)) {
        val widthPx = constraints.maxWidth.toFloat()
        val heightPx = constraints.maxHeight.toFloat()
        val zoom = log2(360.0 * maxWidth.value / (512.0 * camera.width))
        val showStreet = zoom >= 0.0
        var streetReady by remember(showStreet) { mutableStateOf(false) }
        Canvas(Modifier.matchParentSize()) {
            val scale = (size.width / camera.width).toFloat()
            drawContext.canvas.apply {
                save(); translate(size.width / 2, size.height / 2); scale(scale, scale)
                translate(-camera.longitude.toFloat(), mercatorY(camera.latitude).toFloat())
            }
            for (wrap in -1..1) {
                drawContext.canvas.save()
                drawContext.canvas.translate(wrap * 360f, 0f)
                outlines?.let { (countries, regions) ->
                    drawPath(countries, colors.surface)
                    if (camera.width <= 45f) drawPath(regions, colors.outlineVariant, style = Stroke(.55.dp.toPx() / scale))
                    drawPath(countries, colors.outlineVariant, style = Stroke(.8.dp.toPx() / scale))
                }
                drawContext.canvas.restore()
            }
            drawContext.canvas.restore()
        }
        if (showStreet) StreetBasemap(camera.latitude, camera.longitude, zoom, Modifier.matchParentSize()) { streetReady = it }
        groups.asReversed().forEach { group ->
            key(group.id) {
                val point = camera.project(group.latitude, group.longitude, widthPx, heightPx)
                if (point.x in 0f..widthPx && point.y in 0f..heightPx) {
                    Box(
                        Modifier.offset { IntOffset((point.x - 24.dp.toPx()).roundToInt(), (point.y - 39.dp.toPx()).roundToInt()) }
                            .size(48.dp).then(if (interactive) Modifier.clickable { latestSelect(group) } else Modifier)
                            .semantics { contentDescription = "${group.title}，${group.count} 项影像" },
                        contentAlignment = Alignment.Center,
                    ) {
                        val cover = group.cover
                        if (api != null && cover != null) {
                            val mediaId = cover.getInt("media_id")
                            val fileId = cover.getInt("file_id")
                            val image by rememberPreviewResource(api, mediaId, fileId, "thumbnail", 0)
                            Surface(Modifier.size(38.dp).border(if (selected == group.id) 2.dp else 1.dp,
                                if (selected == group.id) colors.primary else colors.surface, RoundedCornerShape(8.dp)),
                                shape = RoundedCornerShape(8.dp), color = colors.surfaceVariant, shadowElevation = 2.dp) {
                                if (image?.url != null) AsyncImage(
                                    rememberPreviewImageRequest(api, mediaId, fileId, requireNotNull(image?.url), "thumbnail"), null,
                                    Modifier.fillMaxSize(), contentScale = ContentScale.Crop,
                                )
                                else Box(contentAlignment = Alignment.Center) { Icon(Icons.Outlined.LocationOn, null, Modifier.size(19.dp)) }
                            }
                            if (group.count > 1) Text(group.count.toString(),
                                Modifier.align(Alignment.BottomEnd).background(colors.primary, CircleShape).padding(horizontal = 5.dp, vertical = 1.dp),
                                color = colors.onPrimary, style = MaterialTheme.typography.labelSmall)
                        } else {
                            Surface(shape = CircleShape, color = colors.primary, contentColor = colors.onPrimary, shadowElevation = 3.dp) {
                                if (group.count == 1) Icon(Icons.Outlined.LocationOn, null, Modifier.padding(5.dp).size(17.dp))
                                else Text(group.count.toString(), Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                                    style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }
                }
            }
        }
        val uri = LocalUriHandler.current
        Surface(Modifier.align(Alignment.BottomStart).padding(6.dp), color = colors.surface.copy(alpha = .88f),
            shape = RoundedCornerShape(5.dp)) {
            Row(Modifier.padding(horizontal = 5.dp), horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                if (streetReady) {
                    Text("OpenFreeMap · © OpenMapTiles", Modifier.then(if (interactive) Modifier.clickable {
                        uri.openUri("https://openfreemap.org/")
                    } else Modifier).padding(vertical = 3.dp),
                        color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelSmall)
                    Text("© OpenStreetMap", Modifier.then(if (interactive) Modifier.clickable {
                        uri.openUri("https://www.openstreetmap.org/copyright")
                    } else Modifier).padding(vertical = 3.dp),
                        color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelSmall)
                } else Text("Natural Earth", Modifier.padding(vertical = 3.dp),
                    color = colors.onSurfaceVariant, style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

private suspend fun readMapLocation(context: Context): Location? = withTimeoutOrNull(8_000) {
    val manager = context.getSystemService(LocationManager::class.java)
    val enabled = manager.getProviders(true)
    val providers = listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER).filter { it in enabled }
    if (providers.isEmpty()) return@withTimeoutOrNull null
    suspendCancellableCoroutine { continuation ->
        val requests = providers.associateWith { CancellationSignal() }
        val executor = ContextCompat.getMainExecutor(context)
        var remaining = requests.size
        fun accept(location: Location?) {
            if (!continuation.isActive) return
            remaining--
            if (location != null || remaining == 0) {
                continuation.resume(location)
                requests.values.forEach(CancellationSignal::cancel)
            }
        }
        continuation.invokeOnCancellation { requests.values.forEach(CancellationSignal::cancel) }
        for ((provider, signal) in requests) {
            if (!continuation.isActive) break
            try {
                LocationManagerCompat.getCurrentLocation(manager, provider, signal, executor) { accept(it) }
            } catch (_: SecurityException) {
                accept(null)
            }
        }
    }
}
