package family.yearly.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import kotlin.math.abs
import kotlin.math.roundToInt

internal val TimelineRailWidth = 48.dp

@Composable
fun TimelineRail(
    days: List<String>,
    current: String,
    hold: (Boolean) -> Unit,
    select: (String) -> Unit,
) {
    val scale = remember(days) { TimelineScale(days) }
    var dragRatio by remember(days) { mutableStateOf<Float?>(null) }
    val currentHold by rememberUpdatedState(hold)
    val currentSelect by rememberUpdatedState(select)
    val primary = MaterialTheme.colorScheme.primary
    val secondary = MaterialTheme.colorScheme.onSurfaceVariant
    val ratio = dragRatio ?: scale.ratio(current).toFloat()
    val day = scale.nearest(ratio.toDouble())
    Column(
        Modifier.width(TimelineRailWidth).fillMaxHeight().padding(vertical = 8.dp).zIndex(1f),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.fillMaxWidth().height(24.dp)
            .background(primary.copy(alpha = .10f), RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) {
            Text(day.take(4), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = primary, maxLines = 1)
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            val trackHeight = (maxHeight - 32.dp).coerceAtLeast(0.dp)
            val markers = remember(scale, trackHeight) { scale.markers(trackHeight.value) }
            val currentY = 16.dp + trackHeight * ratio
            Canvas(
                Modifier.fillMaxSize().clearAndSetSemantics {
                    contentDescription = "拖动时间轴定位日期，起始日期 ${days.first()}，结束日期 ${days.last()}"
                    stateDescription = day
                    progressBarRangeInfo = ProgressBarRangeInfo(
                        days.indexOf(day).toFloat(), 0f..days.lastIndex.toFloat(), days.size - 2,
                    )
                    setProgress {
                        currentSelect(days[it.roundToInt().coerceIn(days.indices)])
                        true
                    }
                }.pointerInput(scale, markers) {
                    detectTapGestures { point ->
                        val target = (point.y - 16.dp.toPx()) / trackHeight.toPx().coerceAtLeast(1f)
                        markers.minByOrNull { abs(scale.ratio(it) - target) }?.let { currentSelect(it) }
                    }
                }.pointerInput(scale, trackHeight) {
                    fun pick(y: Float) {
                        val value = ((y - 16.dp.toPx()) / trackHeight.toPx().coerceAtLeast(1f)).coerceIn(0f, 1f)
                        dragRatio = value
                        currentSelect(scale.nearest(value.toDouble()))
                    }
                    detectDragGestures(
                        onDragStart = { currentHold(true); pick(it.y) },
                        onDragEnd = { dragRatio = null; currentHold(false) },
                        onDragCancel = { dragRatio = null; currentHold(false) },
                    ) { change, _ ->
                        change.consume()
                        pick(change.position.y)
                    }
                },
            ) {
                val x = size.width - 5.dp.toPx()
                val top = 16.dp.toPx()
                val height = trackHeight.toPx()
                drawLine(secondary.copy(alpha = .25f), Offset(x, top), Offset(x, top + height), 1.5.dp.toPx())
                markers.forEach { marker ->
                    drawCircle(primary.copy(alpha = .55f), 2.5.dp.toPx(),
                        Offset(x, top + height * scale.ratio(marker).toFloat()))
                }
                val center = Offset(x, currentY.toPx())
                drawCircle(primary.copy(alpha = .14f), 9.dp.toPx(), center)
                drawCircle(primary, 4.5.dp.toPx(), center)
            }
            markers.forEachIndexed { index, marker ->
                val y = 16.dp + trackHeight * scale.ratio(marker).toFloat()
                if (abs((y - currentY).value) > 26f) {
                    Column(Modifier.offset(y = y - 16.dp).width(38.dp).height(32.dp).clearAndSetSemantics {},
                        verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.End) {
                        if (index == 0 || marker.take(4) != markers[index - 1].take(4)) {
                            Text(marker.take(4), color = secondary, fontWeight = FontWeight.SemiBold, fontSize = 9.sp,
                                lineHeight = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Text(marker.substring(5).replace('-', '.'), color = secondary, fontSize = 9.sp,
                            lineHeight = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            Box(Modifier.offset(y = currentY - 11.dp).size(width = 38.dp, height = 22.dp)
                .background(primary.copy(alpha = .12f), RoundedCornerShape(5.dp)).clearAndSetSemantics {},
                contentAlignment = Alignment.Center) {
                Text(day.substring(5).replace('-', '.'), color = primary, fontWeight = FontWeight.SemiBold,
                    fontSize = 9.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (dragRatio != null) {
                val top = (currentY - 44.dp).coerceIn(0.dp, (maxHeight - 32.dp).coerceAtLeast(0.dp))
                Surface(Modifier.offset(x = 60.dp, y = top).wrapContentWidth(Alignment.Start, unbounded = true)
                    .clearAndSetSemantics {}, shape = CircleShape, shadowElevation = 3.dp) {
                    Text(day.replace('-', '.'), Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        style = MaterialTheme.typography.labelLarge, maxLines = 1)
                }
            }
        }
    }
}
