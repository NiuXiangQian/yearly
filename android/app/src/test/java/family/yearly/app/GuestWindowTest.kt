package family.yearly.app

import org.junit.Assert.*
import org.junit.Test

class GuestWindowTest {
    private fun page(start: Int, total: Int = 123, version: String = "first"): org.json.JSONObject {
        val end = minOf(total, start + 40)
        return json(
            "media_count" to total, "event_count" to 0, "dynamic" to true, "revision" to version,
            "next_offset" to end.takeIf { it < total },
            "items" to (start until end).map { json("id" to it + 1, "kind" to "media") },
        )
    }

    @Test fun allPhotosAreReachableOnce() {
        listOf(1, 19, 20, 21, 39, 40, 41, 123, 200, 2688).forEach { total ->
            var batch = GuestWindow(page(0, total), 0)
            val ids = mutableListOf<Int>()
            repeat(batch.pageCount) { position ->
                val first = position * 20
                if (batch[first] == null) batch = GuestWindow(page(batch.offset(first), total), first, batch)
                val range = batch.range(position)
                assertTrue(range.count() in 1..20)
                ids += range.map { batch[it]!!.getInt("id") }
            }
            assertEquals((1..total).toList(), ids)
        }
    }

    @Test fun jumpingToTheLastPageAndBackUsesAbsoluteOffsets() {
        val first = GuestWindow(page(0), 0)
        val last = GuestWindow(page(first.offset(122)), 122, first)
        assertEquals(120..122, last.range(6))
        assertNull(last[119])
        assertNull(last[123])
        val back = GuestWindow(page(last.offset(119)), 119, last)
        assertEquals(120, back[119]?.getInt("id"))
        assertEquals(100..119, back.range(5))
    }

    @Test fun emptyOrChangedContentsCannotBeConfirmed() {
        val first = GuestWindow(page(0), 0)
        assertThrows(IllegalArgumentException::class.java) { GuestWindow(page(40, version = "new"), 40, first) }
        assertThrows(IllegalArgumentException::class.java) { GuestWindow(page(40, total = 110), 40, first) }
        assertThrows(IllegalArgumentException::class.java) { GuestWindow(page(0, total = 0), 0) }
        val truncated = page(0).apply { getJSONArray("items").remove(0) }
        assertThrows(IllegalArgumentException::class.java) { GuestWindow(truncated, 0) }
    }
}
