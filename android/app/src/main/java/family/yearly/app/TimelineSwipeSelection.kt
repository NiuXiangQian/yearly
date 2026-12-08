package family.yearly.app

import androidx.compose.foundation.MutatePriority
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs

internal data class TimelineSwipeResult(val ids: Set<Int>, val reachedLimit: Boolean = false)

internal fun timelineSwipeRange(
    initial: Set<Int>,
    anchor: Int,
    endpoint: Int,
    ordered: List<Int>,
    limit: Int = 200,
): TimelineSwipeResult {
    val start = ordered.indexOf(anchor)
    val end = ordered.indexOf(endpoint)
    if (start < 0 || end < 0) return TimelineSwipeResult(initial)
    val range = ordered.subList(minOf(start, end), maxOf(start, end) + 1)
    if (anchor in initial) return TimelineSwipeResult(initial - range.toSet())

    val movingRange = if (start <= end) range else range.asReversed()
    val additions = movingRange.filterNot { it in initial }
    val remaining = (limit - initial.size).coerceAtLeast(0)
    return TimelineSwipeResult(initial + additions.take(remaining), additions.size > remaining)
}

@Composable
internal fun Modifier.timelineSwipeSelection(
    state: LazyListState,
    locate: (Offset, Int) -> Int?,
    initial: () -> Set<Int>,
    selectionAt: (Set<Int>, Int, Int) -> TimelineSwipeResult,
    select: (Set<Int>) -> Unit,
    showLimit: () -> Unit,
): Modifier {
    val hit by rememberUpdatedState(locate)
    val initialSelection by rememberUpdatedState(initial)
    val rangeAt by rememberUpdatedState(selectionAt)
    val setSelection by rememberUpdatedState(select)
    val notifyLimit by rememberUpdatedState(showLimit)

    return pointerInput(state) {
        coroutineScope {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false)
                val anchor = hit(down.position, size.width) ?: return@awaitEachGesture
                val horizontal = awaitHorizontalTouchSlopOrCancellation(down.id) { change, _ ->
                    val distance = change.position - down.position
                    if (abs(distance.x) > abs(distance.y)) change.consume()
                } ?: return@awaitEachGesture

                val baseline = initialSelection()
                var point = horizontal.position
                var endpoint = anchor
                var result = rangeAt(baseline, anchor, anchor)
                setSelection(result.ids)
                val width = size.width
                val height = size.height
                fun updateEndpoint(at: Offset = point) {
                    val next = hit(at, width) ?: return
                    if (next == endpoint) return
                    endpoint = next
                    result = rangeAt(baseline, anchor, next)
                    setSelection(result.ids)
                }
                updateEndpoint()
                val edge = minOf(52.dp.toPx(), height / 4f).coerceAtLeast(1f)
                val speed = 500.dp.toPx()
                val edgeScroller = launch {
                    state.scroll(MutatePriority.UserInput) {
                        var previousFrame = withFrameNanos { it }
                        while (isActive) {
                            val frame = withFrameNanos { it }
                            val seconds = ((frame - previousFrame) / 1_000_000_000f).coerceAtMost(.05f)
                            previousFrame = frame
                            val bottom = ((point.y - height + edge) / edge).coerceIn(0f, 1f)
                            val top = ((edge - point.y) / edge).coerceIn(0f, 1f)
                            if (top == bottom) continue
                            val moved = scrollBy((bottom - top) * speed * seconds)
                            if (moved != 0f) {
                                val visiblePoint = Offset(point.x.coerceIn(0f, width.toFloat()), point.y.coerceIn(0f, height - 1f))
                                updateEndpoint(visiblePoint)
                            }
                        }
                    }
                }
                var completed = false
                try {
                    completed = horizontalDrag(horizontal.id) { change ->
                        point = change.position
                        updateEndpoint()
                        change.consume()
                    }
                } finally {
                    edgeScroller.cancel()
                    if (!completed) setSelection(baseline)
                }
                if (completed && result.reachedLimit) notifyLimit()
            }
        }
    }
}
