package family.yearly.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TimelineSwipeSelectionTest {
    private val visible = listOf(10, 11, 12, 13, 20, 21, 22)

    @Test
    fun extendsAcrossDaysAndRetractsToTheCurrentEndpoint() {
        val initial = setOf(10, 22)
        assertEquals(setOf(10, 12, 13, 20, 21, 22), timelineSwipeRange(initial, 12, 21, visible).ids)
        assertEquals(setOf(10, 12, 13, 22), timelineSwipeRange(initial, 12, 13, visible).ids)
    }

    @Test
    fun startingOnSelectedCardRemovesRangeWithoutChangingOtherCards() {
        val initial = setOf(10, 11, 12, 13, 20, 22)
        val result = timelineSwipeRange(initial, 20, 11, visible)
        assertEquals(setOf(10, 22), result.ids)
        assertFalse(result.reachedLimit)
    }

    @Test
    fun limitKeepsNearestCardsInBothSwipeDirections() {
        val forward = timelineSwipeRange(setOf(22), 11, 21, visible, limit = 3)
        val backward = timelineSwipeRange(setOf(22), 21, 11, visible, limit = 3)
        assertEquals(setOf(22, 11, 12), forward.ids)
        assertEquals(setOf(22, 21, 20), backward.ids)
        assertTrue(forward.reachedLimit)
        assertTrue(backward.reachedLimit)
    }
}
