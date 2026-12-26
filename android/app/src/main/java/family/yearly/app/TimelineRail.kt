package family.yearly.app

import android.os.SystemClock
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

internal data class RailLocation(val day: String, val row: String, val offset: Int)

@Stable
internal class TimelineRailState(
    private val scope: CoroutineScope,
    val timeout: (Long) -> Long = { it },
    private val clock: () -> Long = SystemClock::uptimeMillis,
) {
    private enum class Mode { Hidden, Open, Pinned }

    private var mode by mutableStateOf(Mode.Hidden)
    val visible get() = mode != Mode.Hidden
    val pinned get() = mode == Mode.Pinned
    var held by mutableStateOf(false)
        private set
    var showingDate by mutableStateOf(false)
        private set
    var previous by mutableStateOf<RailLocation?>(null)
    var restoring: RailLocation? = null
    private var deadline = 0L
    private var timer: Job? = null

    fun hide(reset: Boolean = false) {
        timer?.cancel()
        timer = null
        mode = Mode.Hidden
        held = false
        showingDate = false
        if (reset) {
            previous = null
            restoring = null
        }
    }

    fun toggle() {
        if (visible) return hide()
        mode = Mode.Open
        showingDate = true
        schedule()
    }

    fun pin() {
        mode = if (pinned) Mode.Open else Mode.Pinned
        showingDate = false
        schedule()
    }

    fun hold() {
        timer?.cancel()
        timer = null
        held = true
        showingDate = false
    }

    fun release() {
        held = false
        showingDate = false
        schedule()
    }

    // Observe travel without consuming scroll or starting a job for every frame.
    fun observeScroll(density: Float) = object : NestedScrollConnection {
        private var distance = 0f
        private var start = 0L
        override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
            if (held || pinned || consumed.y == 0f) return Offset.Zero
            val now = clock()
            if (!visible) {
                // Inertia must not reopen a rail the user has just dismissed.
                if (source != NestedScrollSource.Drag) return Offset.Zero
                if (now - start > 175) {
                    start = now
                    distance = 0f
                }
                distance += abs(consumed.y)
                if (distance <= 86f * density) return Offset.Zero
                mode = Mode.Open
            }
            distance = 0f
            showingDate = false
            schedule()
            return Offset.Zero
        }
    }

    private fun schedule() {
        if (!visible || held || pinned) return
        val duration = timeout(2500L)
        if (duration == Long.MAX_VALUE) {
            timer?.cancel()
            timer = null
            return
        }
        deadline = clock() + duration
        if (timer?.isActive == true) return
        timer = scope.launch {
            while (visible && !held && !pinned) {
                val remaining = deadline - clock()
                if (remaining <= 0L) {
                    mode = Mode.Hidden
                    break
                }
                if (showingDate && remaining > 900) {
                    delay(remaining - 900)
                    showingDate = false
                } else delay(remaining)
            }
        }
    }
}

@Composable
internal fun TimelineRail(
    state: TimelineRailState,
    days: List<String>,
    current: String,
    right: Boolean,
    api: YearlyApi,
    groups: Map<String, List<Memory>>,
    select: (String) -> Unit,
) {
    val scale = remember(days) { TimelineScale(days) }
    var dragRatio by remember(days) { mutableStateOf<Float?>(null) }
    val currentSelect by rememberUpdatedState(select)
    val primary = MaterialTheme.colorScheme.primary
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    val ratio = dragRatio ?: scale.ratio(current).toFloat()
    val day = scale.nearest(ratio.toDouble())
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val height = minOf(404.dp, maxHeight - 24.dp)
        if (height < 140.dp) return@BoxWithConstraints
        val track = height - 118.dp
        val y = 11.dp + track * ratio
        val labels = remember(scale, track) { scale.labels(track.value) }
        val ticks = remember(scale, track) { scale.markers(track.value, spacing = 10f) }
        val edge = if (right) Alignment.CenterEnd else Alignment.CenterStart
        val inset = if (right) Modifier.padding(end = 9.dp) else Modifier.padding(start = 20.dp)
        Box(Modifier.align(edge).then(inset).size(56.dp, height), contentAlignment = Alignment.Center) {
            Surface(
                Modifier.size(56.dp, height),
                shape = CircleShape, shadowElevation = 7.dp,
            ) {}
            IconButton({ state.hide() }, Modifier.align(Alignment.TopCenter)) {
                Icon(Icons.Outlined.Close, "收起日期轴", Modifier.size(19.dp), tint = secondary)
            }
            IconButton(state::pin, Modifier.align(Alignment.BottomCenter)) {
                Icon(if (state.pinned) Icons.Filled.PushPin else Icons.Outlined.PushPin,
                    if (state.pinned) "取消固定日期轴" else "保持日期轴展开", Modifier.size(18.dp),
                    tint = if (state.pinned) primary else secondary)
            }
            Box(
                Modifier.size(56.dp, height - 96.dp)
                    .clearAndSetSemantics {
                        contentDescription = "拖动时间轴定位日期"
                        stateDescription = day
                        progressBarRangeInfo = ProgressBarRangeInfo(days.indexOf(day).toFloat(),
                            0f..days.lastIndex.toFloat(), days.size - 2)
                        setProgress {
                            state.release()
                            currentSelect(days[it.roundToInt().coerceIn(days.indices)])
                            true
                        }
                    }
                    .pointerInput(state, scale, track, right) {
                        val padding = 11.dp.toPx()
                        val length = track.toPx()
                        val labelRadius = 22.dp.toPx()
                        val slop = 4.dp.toPx()
                        awaitEachGesture {
                            val down = awaitFirstDown()
                            down.consume()
                            val labelSide = if (right) down.position.x < 34.dp.toPx() else down.position.x > 22.dp.toPx()
                            fun position(point: Offset): Float {
                                val y = point.y - padding
                                if (labelSide && abs(point.y - down.position.y) < slop) {
                                    val label = labels.minByOrNull { abs(length * it.position - y) }
                                    if (label != null && abs(length * label.position - y) <= labelRadius) {
                                        return scale.ratio(label.day).toFloat()
                                    }
                                }
                                return (y / length).coerceIn(0f, 1f)
                            }
                            // Keep the full track alive even if the finger rests before moving.
                            state.hold()
                            try {
                                dragRatio = position(down.position)
                                while (true) {
                                    val change = awaitPointerEvent().changes.singleOrNull() ?: break
                                    if (change.id != down.id || change.isConsumed) break
                                    val target = position(change.position)
                                    change.consume()
                                    if (!change.pressed) {
                                        currentSelect(scale.nearest(target.toDouble()))
                                        break
                                    }
                                    dragRatio = target
                                }
                            } finally {
                                dragRatio = null
                                state.release()
                            }
                        }
                    },
            ) {
                val x = if (right) 44.dp else 12.dp
                Canvas(Modifier.fillMaxSize()) {
                    val px = x.toPx()
                    val start = 11.dp.toPx()
                    val end = start + track.toPx()
                    drawLine(secondary.copy(alpha = .25f), Offset(px, start), Offset(px, end), 1.5.dp.toPx())
                    for (tick in ticks) {
                        val row = start + track.toPx() * scale.ratio(tick).toFloat()
                        drawLine(secondary.copy(alpha = .6f), Offset(px, row),
                            Offset(px + (if (right) -5.dp else 5.dp).toPx(), row), 1.dp.toPx())
                    }
                }
                labels.forEach { marker ->
                    val active = day.startsWith(marker.prefix)
                    Box(Modifier.offset(x = if (right) 1.dp else 17.dp, y = track * marker.position)
                        .size(38.dp, 22.dp), contentAlignment = Alignment.Center) {
                        Text(marker.title, color = if (active) primary else secondary, maxLines = 1,
                            fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
                            fontSize = 12.sp, lineHeight = 15.sp)
                    }
                }
                Box(Modifier.offset(x - 8.dp, y - 13.dp).size(16.dp, 26.dp).background(primary, CircleShape),
                    contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.DragHandle, null, Modifier.size(13.dp), tint = MaterialTheme.colorScheme.onPrimary)
                }
            }
        }
        if (state.showingDate || dragRatio != null) {
            val anchor = if (right) Alignment.TopEnd else Alignment.TopStart
            val x = if (right) -75.dp else 86.dp
            val top = (maxHeight - height) / 2 + 48.dp + y - 29.dp
            RailDateBubble(day, api, groups[day].orEmpty(),
                Modifier.align(anchor).offset(x, top).widthIn(max = maxWidth - 96.dp).clearAndSetSemantics {})
        }
    }
}

@Composable
private fun RailDateBubble(day: String, api: YearlyApi, items: List<Memory>, modifier: Modifier) {
    val date = remember(day) { LocalDate.parse(day) }
    val item = items.firstOrNull { it.kind == "media" && it.primary != null }
    var ready by remember(day) { mutableStateOf(false) }
    LaunchedEffect(day) { delay(150); ready = true }
    Surface(modifier, shape = RoundedCornerShape(14.dp), shadowElevation = 6.dp) {
        Row(Modifier.padding(start = 8.dp, end = 12.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            Box(Modifier.size(42.dp).clip(RoundedCornerShape(8.dp))
                .background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
                if (ready && item != null)
                    PreviewImage(api, item, Modifier.fillMaxSize(), "thumbnail", showBadge = false, showRetry = false)
                else Icon(Icons.Outlined.DateRange, null, tint = MaterialTheme.colorScheme.onPrimaryContainer)
            }
            Column {
                Text(date.format(DateTimeFormatter.ofPattern("yyyy年M月d日", Locale.CHINA)),
                    style = MaterialTheme.typography.titleSmall, maxLines = 1)
                val count = if (items.isEmpty()) "" else " · 已加载 " + items.size + " 项"
                Text(date.format(DateTimeFormatter.ofPattern("E", Locale.CHINA)) + count,
                    style = MaterialTheme.typography.bodySmall, maxLines = 1)
            }
        }
    }
}
