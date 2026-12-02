package family.yearly.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import java.time.LocalDate
import kotlin.math.max
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class PhotoMapGroup(val raw: JSONObject) {
    val id = raw.getString("id")
    val count = raw.getInt("count")
    val latitude = raw.getDouble("latitude").toFloat()
    val longitude = raw.getDouble("longitude").toFloat()
    val title = raw.text("name").ifEmpty { "%.3f°, %.3f°".format(latitude, longitude) }
}

private data class MapCamera(
    val latitude: Float = 20f,
    val longitude: Float = 0f,
    val width: Float = 360f,
) {
    fun project(lat: Float, lon: Float, pixels: Float, height: Float): Offset {
        val delta = (lon - longitude + 540f) % 360f - 180f
        val scale = pixels / width
        return Offset(pixels / 2 + delta * scale, height / 2 - (lat - latitude) * scale)
    }

    companion object {
        fun fit(bounds: JSONObject?): MapCamera {
            if (bounds == null) return MapCamera()
            val west = bounds.getDouble("west").toFloat()
            val east = bounds.getDouble("east").toFloat()
            val south = bounds.getDouble("south").toFloat()
            val north = bounds.getDouble("north").toFloat()
            val span = (east - west + 360f) % 360f
            val center = (west + span / 2 + 540f) % 360f - 180f
            return MapCamera(
                (north + south) / 2,
                center,
                (max(span, (north - south) * 1.5f) * 1.4f).coerceIn(12f, 360f),
            )
        }
    }
}

@Composable
fun PhotoMapScreen(model: AppModel, close: () -> Unit, navigate: (Destination) -> Unit) {
    val filter = remember { model.filter }
    var groupId by rememberSaveable { mutableStateOf<String?>(null) }
    var unlocated by rememberSaveable { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var refresh by remember { mutableIntStateOf(0) }
    var summary by remember { mutableStateOf<JSONObject?>(null) }
    val filters =
        remember(filter) {
            buildList {
                filter.uploader?.let { add("owner_id" to it.toString()) }
                filter.restriction?.let { add("restriction" to it.parameter) }
                if (filter.type.isNotBlank()) add("media_type" to filter.type)
                filter.people.sorted().forEach { add("child_id" to it.toString()) }
                if (filter.start.isNotEmpty()) add("start" to filter.start)
                if (filter.end.isNotEmpty())
                    add("end" to LocalDate.parse(filter.end).plusDays(1).toString())
            }
        }
    LaunchedEffect(refresh) {
        error = ""
        try {
            summary = model.api.getObject(YearlyApi.query("/media/map", filters), true)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            error = failure.message ?: "地图影像读取失败"
        }
    }
    val data = summary
    val groups = remember(data) { data?.objects("groups")?.map(::PhotoMapGroup).orEmpty() }
    val chosen = groups.firstOrNull { it.id == groupId }
    Column(Modifier.fillMaxSize()) {
        PageBar(
            chosen?.title ?: if (unlocated) "未记录位置" else "照片地图",
            if (chosen != null || unlocated)
                ({
                    groupId = null
                    unlocated = false
                })
            else close,
            actions = {
                if (chosen == null && !unlocated)
                    IconButton({ refresh++ }) { Icon(Icons.Outlined.Refresh, "刷新照片地图") }
            },
        )
        if (error.isNotEmpty()) {
            ErrorBanner(error)
            TextButton({ refresh++ }) { Text("重新加载") }
        } else if (data == null) {
            LinearProgressIndicator(Modifier.fillMaxWidth())
        } else if (chosen != null || unlocated) {
            val parameters =
                filters +
                    if (unlocated) listOf("scope" to "unlocated")
                    else
                        listOf(
                            "group" to requireNotNull(chosen).id,
                            "level" to data.getString("level"),
                        )
            val pages = remember(chosen?.id, unlocated) { NetworkPages() }
            LaunchedEffect(pages, pages.page, pages.retry, model.revision) {
                pages.load {
                    model.api.getObject(
                        YearlyApi.query(
                            "/media/map/items",
                            parameters + ("page" to pages.page.toString()),
                        ),
                        true,
                    )
                }
            }
            LazyColumn(
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(pages.rows, key = { it.getInt("id") }) { row ->
                    val memory = Memory(row)
                    MediaListRow(model.api, memory) {
                        navigate(
                            Destination("media", memory, collection = pages.rows.map(::Memory))
                        )
                    }
                }
                item { pages.Footer("暂无影像", "加载更多影像") }
            }
            androidx.activity.compose.BackHandler {
                groupId = null
                unlocated = false
            }
        } else {
            LazyColumn(
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (groups.isNotEmpty())
                    item {
                        PhotoMapCanvas(groups, data.optJSONObject("bounds")) { groupId = it.id }
                    }
                item {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            "已记录位置 · ${data.getInt("located_total")} 项",
                            Modifier.weight(1f),
                            style = MaterialTheme.typography.titleMedium,
                        )
                        val missing = data.optInt("unlocated_total")
                        if (missing > 0)
                            TextButton({ unlocated = true }) { Text("未记录位置 · $missing 项") }
                    }
                    if (groups.isEmpty())
                        Text("当前筛选范围内没有带位置的影像。", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                items(groups, key = { it.id }) { group ->
                    Surface(onClick = { groupId = group.id }, shape = MaterialTheme.shapes.small) {
                        Row(
                            Modifier.fillMaxWidth().padding(12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                Icons.Outlined.LocationOn,
                                null,
                                tint = MaterialTheme.colorScheme.primary,
                            )
                            Text(group.title, Modifier.weight(1f))
                            Text("${group.count} 项", style = MaterialTheme.typography.bodySmall)
                            Icon(Icons.Outlined.ChevronRight, null)
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun PhotoMapCanvas(
    groups: List<PhotoMapGroup>,
    bounds: JSONObject?,
    select: (PhotoMapGroup) -> Unit,
) {
    val context = LocalContext.current
    val outlines by
        produceState<Pair<Path, Path>?>(null) {
            value =
                withContext(Dispatchers.IO) {
                    // The bundled Natural Earth outlines use WGS-84 and hundredths of a degree.
                    val map =
                        context.assets.open("world-map.json").bufferedReader().use {
                            JSONObject(it.readText())
                        }
                    fun JSONArray.toPath() =
                        Path().apply {
                            for (index in 0 until length()) {
                                val ring = getJSONArray(index)
                                moveTo(ring.getInt(0) / 100f, -ring.getInt(1) / 100f)
                                for (i in 2 until ring.length() step 2) {
                                    lineTo(ring.getInt(i) / 100f, -ring.getInt(i + 1) / 100f)
                                }
                                close()
                            }
                        }
                    map.getJSONArray("countries").toPath() to map.getJSONArray("regions").toPath()
                }
        }
    val fit = remember(bounds) { MapCamera.fit(bounds) }
    var camera by remember(fit) { mutableStateOf(fit) }
    val originalSelection by rememberUpdatedState(select)
    val water = MaterialTheme.colorScheme.surfaceVariant
    val land = MaterialTheme.colorScheme.surface
    val border = MaterialTheme.colorScheme.outlineVariant
    val marker = MaterialTheme.colorScheme.primary
    val glyph = MaterialTheme.colorScheme.onPrimary
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Box {
            Canvas(
                Modifier.fillMaxWidth()
                    .height(230.dp)
                    .clip(MaterialTheme.shapes.medium)
                    .background(water)
                    .semantics { contentDescription = "拍摄地点地图" }
                    .pointerInput(fit) {
                        detectTransformGestures { _, pan, zoom, _ ->
                            val current = camera
                            val degrees = current.width / size.width
                            camera =
                                MapCamera(
                                    (current.latitude + pan.y * degrees).coerceIn(-85f, 85f),
                                    (current.longitude - pan.x * degrees + 540f) % 360f - 180f,
                                    (current.width / zoom).coerceIn(.025f, 360f),
                                )
                        }
                    }
                    .pointerInput(groups) {
                        detectTapGestures { tap ->
                            val group =
                                groups.minByOrNull {
                                    (camera.project(
                                            it.latitude,
                                            it.longitude,
                                            size.width.toFloat(),
                                            size.height.toFloat(),
                                        ) - tap)
                                        .getDistanceSquared()
                                }
                            if (
                                group != null &&
                                    (camera.project(
                                            group.latitude,
                                            group.longitude,
                                            size.width.toFloat(),
                                            size.height.toFloat(),
                                        ) - tap)
                                        .getDistance() <= 26.dp.toPx()
                            )
                                originalSelection(group)
                        }
                    }
            ) {
                val scale = size.width / camera.width
                drawContext.canvas.apply {
                    save()
                    translate(size.width / 2, size.height / 2)
                    scale(scale, scale)
                    translate(-camera.longitude, camera.latitude)
                }
                for (wrap in -1..1) {
                    drawContext.canvas.save()
                    drawContext.canvas.translate(wrap * 360f, 0f)
                    outlines?.let { (countries, regions) ->
                        drawPath(countries, land)
                        if (camera.width <= 45f)
                            drawPath(regions, border, style = Stroke(.55.dp.toPx() / scale))
                        drawPath(countries, border, style = Stroke(.8.dp.toPx() / scale))
                    }
                    drawContext.canvas.restore()
                }
                drawContext.canvas.restore()
                for (group in groups.asReversed()) {
                    val point =
                        camera.project(group.latitude, group.longitude, size.width, size.height)
                    drawCircle(glyph, 10.dp.toPx(), point)
                    drawCircle(marker, 8.dp.toPx(), point)
                }
            }
            Surface(
                Modifier.align(Alignment.BottomEnd).padding(8.dp),
                shape = MaterialTheme.shapes.small,
            ) {
                Row {
                    IconButton({
                        camera = camera.copy(width = (camera.width * 1.5f).coerceAtMost(360f))
                    }) {
                        Icon(Icons.Outlined.Remove, "缩小地图")
                    }
                    IconButton({
                        camera = camera.copy(width = (camera.width / 1.5f).coerceAtLeast(.025f))
                    }) {
                        Icon(Icons.Outlined.Add, "放大地图")
                    }
                    IconButton({ camera = fit }) { Icon(Icons.Outlined.MyLocation, "重置地图范围") }
                }
            }
        }
        Text(
            "底图 Natural Earth",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.labelSmall,
        )
    }
}
