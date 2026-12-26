package family.yearly.app

import android.os.SystemClock
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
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

internal val TimelineRailWidth = 48.dp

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
    var previous by mutableStateOf<RailLocation?>(null)
    var restoring: RailLocation? = null
    private var deadline = 0L
    private var timer: Job? = null

    fun hide(reset: Boolean = false) {
        timer?.cancel()
        timer = null
        mode = Mode.Hidden
        held = false
        if (reset) {
            previous = null
            restoring = null
        }
    }

    fun toggle() {
        if (visible) return hide()
        mode = Mode.Open
        schedule()
    }

    fun pin() {
        mode = if (pinned) Mode.Open else Mode.Pinned
        schedule()
    }

    fun hold() {
        timer?.cancel()
        timer = null
        held = true
    }

    fun release() {
        held = false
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
                delay(remaining)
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
    select: (String, Boolean) -> Unit,
) {
    val scale = remember(days) { TimelineScale(days) }
    var dragRatio by remember(days) { mutableStateOf<Float?>(null) }
    val currentSelect by rememberUpdatedState(select)
    val primary = MaterialTheme.colorScheme.primary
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
        Box(Modifier.align(edge).size(TimelineRailWidth, height), contentAlignment = Alignment.Center) {
            IconButton({ state.hide() }, Modifier.align(Alignment.TopCenter)) {
                RailIcon(Icons.Outlined.Close, "收起日期轴")
            }
            IconButton(state::pin, Modifier.align(Alignment.BottomCenter)) {
                RailIcon(if (state.pinned) Icons.Filled.PushPin else Icons.Outlined.PushPin,
                    if (state.pinned) "取消固定日期轴" else "保持日期轴展开")
            }
            Box(
                Modifier.size(TimelineRailWidth, height - 96.dp)
                    .clearAndSetSemantics {
                        contentDescription = "拖动时间轴定位日期"
                        stateDescription = day
                        progressBarRangeInfo = ProgressBarRangeInfo(days.indexOf(day).toFloat(),
                            0f..days.lastIndex.toFloat(), days.size - 2)
                        setProgress {
                            state.release()
                            currentSelect(days[it.roundToInt().coerceIn(days.indices)], false)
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
                            val labelSide = if (right) down.position.x < size.width - 12.dp.toPx() else down.position.x > 12.dp.toPx()
                            var yearStart = false
                            fun position(point: Offset): Float {
                                yearStart = false
                                val y = point.y - padding
                                if (labelSide && abs(point.y - down.position.y) < slop) {
                                    val label = labels.minByOrNull { abs(length * it.position - y) }
                                    if (label != null && abs(length * label.position - y) <= labelRadius) {
                                        yearStart = label.prefix.length == 4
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
                                        currentSelect(scale.nearest(target.toDouble()), yearStart)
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
                val x = if (right) TimelineRailWidth - 5.dp else 5.dp
                Canvas(Modifier.fillMaxSize()) {
                    val px = x.toPx()
                    val start = 11.dp.toPx()
                    fun mark(from: Offset, to: Offset) {
                        drawLine(Color.Black.copy(alpha = .4f), from, to, 2.dp.toPx())
                        drawLine(Color.White.copy(alpha = .9f), from, to, 1.dp.toPx())
                    }
                    mark(Offset(px, start), Offset(px, start + track.toPx()))
                    for (tick in ticks) {
                        val row = start + track.toPx() * scale.ratio(tick).toFloat()
                        mark(Offset(px, row), Offset(px + (if (right) -5.dp else 5.dp).toPx(), row))
                    }
                }
                val ink = with(LocalDensity.current) {
                    TextStyle(
                        fontSize = if (fontScale > 1.1f) 13.dp.toSp() else 12.sp,
                        lineHeight = 17.dp.toSp(),
                        shadow = Shadow(Color.Black, Offset(0f, .5.dp.toPx()), 1.5.dp.toPx()),
                    )
                }
                labels.forEach { marker ->
                    val active = day.startsWith(marker.prefix)
                    Box(Modifier.offset(x = if (right) 0.dp else 11.dp, y = track * marker.position)
                        .size(37.dp, 22.dp), contentAlignment = Alignment.Center) {
                        Text(marker.title, color = Color.White, maxLines = 1, style = ink,
                            fontWeight = if (active) FontWeight.Black else FontWeight.SemiBold)
                    }
                }
                val thumb = if (dragRatio != null) 10.dp else 8.dp
                val thumbHeight = if (dragRatio != null) 30.dp else 24.dp
                Box(Modifier.offset(x - thumb / 2, y - thumbHeight / 2).size(thumb, thumbHeight)
                    .background(primary, CircleShape).border(1.dp, Color.White, CircleShape))
            }
        }
        if (dragRatio != null) {
            val anchor = if (right) Alignment.TopEnd else Alignment.TopStart
            val x = if (right) -58.dp else 58.dp
            val top = (maxHeight - height) / 2 + 48.dp + y - 15.dp
            val date = remember(day) { LocalDate.parse(day).format(DateTimeFormatter.ofPattern("yyyy年M月d日 E", Locale.CHINA)) }
            Text(date, color = Color.White, style = MaterialTheme.typography.titleSmall, maxLines = 1,
                modifier = Modifier.align(anchor).offset(x, top).widthIn(max = maxWidth - 68.dp)
                    .background(Color.Black.copy(alpha = .62f), CircleShape)
                    .padding(horizontal = 10.dp, vertical = 6.dp).clearAndSetSemantics {})
        }
    }
}

// Outline just the glyph so the image behind the button stays visible.
@Composable
private fun RailIcon(icon: ImageVector, description: String) {
    Box(contentAlignment = Alignment.Center) {
        for ((dx, dy) in listOf(-1 to 0, 1 to 0, 0 to -1, 0 to 1)) {
            Icon(icon, null, Modifier.offset(dx.dp, dy.dp).size(18.dp), tint = Color.Black.copy(alpha = .45f))
        }
        Icon(icon, description, Modifier.size(18.dp), tint = Color.White)
    }
}
