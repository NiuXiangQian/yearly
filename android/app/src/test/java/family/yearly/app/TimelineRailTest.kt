package family.yearly.app

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class TimelineRailTest {
    @Test fun cancellationOnlyRestoresTheCurrentFilterAndOrder() {
        val loaded = TimelineFilter(people = setOf(4), ascending = true)
        val target = loaded.copy(anchor = "2024-02-29")
        assertTrue(target.isDateJumpFrom(loaded))
        assertTrue(target.isDateJumpFrom(loaded.copy(anchor = "2023-01-02")))
        assertFalse(target.isDateJumpFrom(null))
        assertFalse(target.isDateJumpFrom(target))
        assertFalse(target.isDateJumpFrom(loaded.copy(people = setOf(5))))
        assertFalse(target.isDateJumpFrom(loaded.copy(ascending = false)))
        assertFalse(target.isDateJumpFrom(loaded.copy(anchorMedia = 7)))
        assertFalse(loaded.isDateJumpFrom(target))
    }

    @Test fun sparseYearKeepsItsOwnLabelAndEveryDateRemainsReachable() {
        val days = listOf("2025-12-31") + (1..30).map { "2026-10-" + it.toString().padStart(2, '0') }
        for (ordered in listOf(days, days.reversed())) {
            val scale = TimelineScale(ordered)
            assertEquals(listOf("2025-12-31", "2026-10-01"), scale.labels(292f).map { it.day }.sorted())
            for (day in ordered) assertEquals(day, scale.nearest(scale.ratio(day)))
        }
    }

    @Test fun onlyValidDatesParticipateInScrubbing() {
        val dates = listOf("2025-10-14", "2026-02-30", "日期未知", "2025-10-14")
        val loaded = setOf("2026-12-24", "2024-02-29", "2025-10-14")
        val expected = listOf("2026-12-24", "2025-10-14", "2024-02-29")
        assertEquals(expected, TimelineScale.orderedDays(dates, loaded, ascending = false))
        assertEquals(expected.reversed(), TimelineScale.orderedDays(dates, loaded, ascending = true))
    }

    @Test fun accessibilityCanExtendTheTimeToAct() = runTest {
        val rail = TimelineRailState(this, timeout = { Long.MAX_VALUE }) { testScheduler.currentTime }
        rail.toggle()
        advanceTimeBy(60_000)
        assertTrue(rail.visible)
        rail.toggle()
        assertFalse(rail.visible)
    }

    @Test fun yearLabelsMarkAndSelectTheEarliestDayInBothOrders() {
        val dates = listOf("2026-12-24", "2026-03-08", "2025-10-14", "2025-01-01", "2024-02-29")
        val firstDays = listOf("2024-02-29", "2025-01-01", "2026-03-08")
        for (ordered in listOf(dates, dates.reversed())) {
            val scale = TimelineScale(ordered)
            val labels = scale.labels(292f)
            assertEquals(firstDays, labels.map { it.day }.sorted())
            labels.forEach {
                assertEquals(scale.ratio(it.day), it.position.toDouble(), 0.000001)
                assertEquals(it.day, scale.nearest(it.position.toDouble()))
            }
        }
    }

    @Test fun yearTargetChecksUnloadedDaysWithoutCrossingIntoAnotherYear() {
        val days = listOf("2026-01-02", "2025-05-01", "2025-03-11", "2025-01-01")
        for (ordered in listOf(days, days.reversed())) {
            assertEquals("2025-03-11", TimelineScale.yearTarget(ordered, "2025-01-01") { it == "2025-01-01" })
            assertEquals("2025-05-01", TimelineScale.yearTarget(ordered, "2025-03-11") { it == "2025-03-11" })
            assertEquals("2025-05-01", TimelineScale.yearTarget(ordered, "2025-05-01") { true })
        }
    }

    @Test fun labelsAdaptToTheVisibleRange() {
        val years = TimelineScale(listOf("2026-12-24", "2026-05-18", "2025-10-14", "2020-01-02"))
        assertEquals(listOf("2026", "2025", "2020"), years.labels(292f).map { it.title })
        val months = TimelineScale(listOf("2026-10-10", "2026-11-08", "2026-11-09"))
        assertEquals(listOf("10月", "11月"), months.labels(292f).map { it.title })
        assertEquals("2026-11-08", months.labels(292f).last().day)
        val dates = (1..30).map { "2026-10-" + it.toString().padStart(2, '0') }
        val scale = TimelineScale(dates)
        val labels = scale.labels(292f)
        assertEquals("01日", labels.first().title)
        assertEquals("30日", labels.last().title)
        assertTrue(labels.zipWithNext().all { (a, b) -> (b.position - a.position) * 292f >= 40f })
        assertEquals(dates, scale.markers(292f, spacing = 10f))
        dates.forEach { assertEquals(it, scale.nearest(scale.ratio(it))) }
    }

    @Test fun theRailStaysUpWhileHeldOrPinnedAndCanAlwaysBeClosed() = runTest {
        val rail = TimelineRailState(this) { testScheduler.currentTime }
        assertFalse(rail.visible)
        rail.toggle()
        advanceTimeBy(2400)
        assertTrue(rail.visible)
        rail.hold()
        advanceTimeBy(5000)
        assertTrue(rail.held)
        assertTrue(rail.visible)
        rail.release()
        rail.pin()
        advanceTimeBy(5000)
        assertTrue(rail.pinned)
        rail.pin()
        advanceTimeBy(2501)
        assertFalse(rail.visible)
        rail.toggle()
        rail.pin()
        rail.hide()
        assertFalse(rail.visible)
        assertFalse(rail.pinned)
    }

    @Test fun fastScrollingOpensTheRailDirectlyWithoutConsumingPhotoScroll() = runTest {
        val rail = TimelineRailState(this) { testScheduler.currentTime }
        val observer = rail.observeScroll(2f)
        fun step(y: Float) = observer.onPostScroll(Offset(0f, y), Offset.Zero, NestedScrollSource.Drag)
        assertEquals(Offset.Zero, step(120f))
        assertFalse(rail.visible)
        advanceTimeBy(250)
        step(100f)
        assertFalse(rail.visible)
        step(80f)
        assertTrue(rail.visible)
        advanceTimeBy(2400)
        assertTrue(rail.visible)
        rail.hold()
        advanceTimeBy(3000)
        assertTrue(rail.visible)
        rail.release()
        advanceTimeBy(2501)
        assertFalse(rail.visible)
    }

    @Test fun inertiaExtendsAnOpenRailButDoesNotReopenItAfterClosing() = runTest {
        val rail = TimelineRailState(this) { testScheduler.currentTime }
        val observer = rail.observeScroll(1f)
        fun move(source: NestedScrollSource) = observer.onPostScroll(Offset(0f, -120f), Offset.Zero, source)
        move(NestedScrollSource.Drag)
        assertTrue(rail.visible)
        advanceTimeBy(2300)
        move(NestedScrollSource.Fling)
        advanceTimeBy(500)
        assertTrue(rail.visible)
        rail.toggle()
        assertFalse(rail.visible)
        assertEquals(Offset.Zero, move(NestedScrollSource.Fling))
        assertFalse(rail.visible)
        move(NestedScrollSource.Drag)
        assertTrue(rail.visible)
        rail.hide()
    }
}
