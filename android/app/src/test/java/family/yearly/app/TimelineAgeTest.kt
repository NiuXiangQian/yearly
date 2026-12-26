package family.yearly.app

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class TimelineAgeTest {
    private fun media(day: String = "2026-01-01", age: String = "8 个月 12 天", type: String = "photo") =
        Memory(JSONObject("""
            {"id":1, "kind":"media", "timeline_day":"2026-04-12", "taken_at_local":"${day}T04:00:00", "media_type":"$type",
             "children":[
                {"id":1,"profile_type":"child","name":"小禾","nickname":"禾禾","age":"$age"},
                {"id":2,"profile_type":"person","relationship":"孩子","name":"小满","age":"3 岁 2 个月"},
                {"id":3,"profile_type":"person","relationship":"妈妈","name":"妈妈","age":"32 岁"},
                {"id":4,"profile_type":"pet","name":"豆豆","age":"4 岁"},
                {"id":5,"profile_type":"child","name":"月月","age":null},
                {"id":6,"profile_type":"child","name":"冬冬","age":"1 岁","growth_enabled":false},
                {"id":7,"profile_type":"child","name":"乐乐","age":"   "}
             ]}
        """.trimIndent()))

    @Test fun usesAssociatedChildrenFromAllRowsBeforeFolding() {
        val other = Memory(JSONObject("""{"id":8,"kind":"media","taken_at_local":"2026-01-01T05:00:00"}"""))
        val firstRows = List(9) { other }
        assertTrue(DayAge.summarize(firstRows).isEmpty())
        val items = listOf("photo", "live_photo", "video").map { media(type = it) }
        for (item in items) {
            assertEquals(listOf("禾禾 8个月12天", "小满 3岁2个月"), DayAge.summarize(firstRows + item).map { it.caption })
        }
        assertEquals(2, DayAge.summarize(firstRows + items).size)
    }

    @Test fun groupsByProfileAndUsesCaptureRangeRegardlessOfUploadOrder() {
        val earlier = media("2025-04-17", "出生前")
        val current = media()
        val ages = DayAge.summarize(listOf(current, earlier, media("2025-04-20", "出生当天")))
        assertEquals("禾禾 出生前至8个月12天", ages.first().caption)
        assertEquals(ages, DayAge.summarize(listOf(earlier, current)))
        val namesake = media().raw.apply { getJSONArray("children").getJSONObject(0).put("id", 9) }
        assertEquals(3, DayAge.summarize(listOf(current, Memory(namesake))).size)
    }

    @Test fun firstPageCanShowAChildOnlyPresentOnLaterPages() {
        val page = TimelinePage.parse(JSONObject("""
            {"total":41,"items":[{"id":1,"kind":"media","timeline_day":"2026-12-24"}],
             "split_day_ages":{"2026-12-24":[{"name":"禾禾","age":"8 个月 12 天"}],"2026-12-23":[]}}
        """.trimIndent()))
        assertTrue(DayAge.summarize(page.items).isEmpty())
        assertEquals("禾禾 8个月12天", page.splitDayAges.getValue("2026-12-24").single().caption)
        assertTrue(page.splitDayAges.getValue("2026-12-23").isEmpty())
        for (route in listOf("recent", "favorites", "profile-album")) {
            assertEquals("true", Destination(route).albumParameters(null, null, false).toMap()["include_day_ages"])
        }
    }

    @Test fun omitsUnknownCapturesAndNonMedia() {
        for (raw in listOf(media().raw.put("time_unknown", true), media().raw.put("kind", "event"),
            media().raw.put("kind", "folder"), media().raw.put("taken_at_local", JSONObject.NULL))) {
            assertTrue(DayAge.summarize(listOf(Memory(raw))).isEmpty())
        }
    }
}
