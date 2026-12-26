package family.yearly.app

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class SmartOrganizationTest {
    private fun photo(id: Int, time: String = "09:20:00", day: String = "2026-12-24",
        hash: String = "photo$id", type: String = "photo", live: String? = null, tags: List<String> = listOf("海滩")): Memory {
        val files = mutableListOf(json("id" to id, "file_role" to "original", "file_size" to 200, "sha256" to hash))
        if (live != null) files += json("id" to id + 900, "file_role" to "live_video", "file_size" to 100, "sha256" to live)
        return Memory(json("id" to id, "kind" to "media", "media_type" to type, "timeline_day" to day,
            "taken_at_local" to "${day}T$time", "tags" to tags, "files" to files,
            "is_favorite" to (id == 3), "share_allowed" to (id != 3), "capture_stack" to if (id in 1..6) "sample" else null))
    }

    private fun face(id: Int, media: Int, score: Double = .94, second: Double = .65, ignored: Boolean = false,
        linked: Int? = null, anchor: Int? = 123): PendingSubject {
        val options = listOf(json("child_id" to 7, "similarity" to score), json("child_id" to 8, "similarity" to second))
        return PendingSubject(photo(media), json("id" to id, "review_group_id" to anchor, "ignored" to ignored, "child_id" to linked,
            "candidates" to options, "box" to listOf(.25, .21, .4, .35)), false)
    }

    private fun pet(id: Int, selection: String = "reference-$id") = PendingSubject(photo(id),
        json("index" to 0, "selection_key" to selection, "candidates" to listOf(json("child_id" to 9, "similarity" to .92))), true)

    private val family = Profile(json("id" to 7, "name" to "家人", "profile_type" to "child"))
    private val dog = Profile(json("id" to 9, "name" to "豆豆", "profile_type" to "pet", "species" to "狗"))

    @Test fun reviewedPeopleAmbiguousFacesAndPetsRemainSeparate() {
        val subjects = listOf(face(1, 7), face(2, 8), face(3, 8), face(4, 9, score = .82, second = .8),
            face(5, 10, ignored = true), face(6, 10, linked = 7), face(7, 11, anchor = null), pet(7), pet(8))
        val organized = organizeSubjects(subjects)
        assertEquals(2, organized.groups.size)
        assertEquals(listOf(1, 2), organized.groups[0].map { it.row.getInt("id") })
        assertEquals(listOf(3, 4, 7), organized.singles.map { it.row.getInt("id") })
        assertTrue(organized.groups[1].all { it.pet })
        assertEquals(.25f, subjects.first().box!!.first())
        val (endpoint, request) = pendingRequest(listOf(subjects[1]), family, subjects)
        assertEquals("/faces/review/confirm-group", endpoint)
        assertEquals(setOf(2), request.ids("face_ids"))
        val (petsPath, animals) = pendingRequest(organized.groups[1], dog, subjects)
        assertEquals("/pets/review/confirm-group", petsPath)
        assertEquals(listOf("reference-7", "reference-8"), animals.objects("targets").map { it.getString("selection_key") })
        assertThrows(IllegalArgumentException::class.java) { pendingRequest(listOf(pet(7, "obsolete")), dog, subjects) }
        assertThrows(IllegalArgumentException::class.java) { pendingRequest(listOf(subjects[1], subjects[2]), family, subjects) }
        assertThrows(IllegalArgumentException::class.java) { pendingRequest(listOf(subjects[4]), family, subjects) }
        assertThrows(IllegalArgumentException::class.java) { pendingRequest(listOf(subjects.first()), dog, subjects) }
    }

    @Test fun groupLimitAndUnknownPerson() {
        val entries = (1..26).map { PendingSubject(photo(it), json("id" to it, "review_group_id" to 4), false) }
        val parts = organizeSubjects(entries)
        assertEquals(24, parts.groups.single().size)
        assertEquals(2, parts.singles.size)
        assertNull(parts.groups.single().first().profile)
    }

    @Test fun sameDayMakesOneStoryWithTwelvePicksAndSafeReplacement() {
        val media = (1..86).map { photo(it) }.reversed()
        val story = SmartStory.stories(media + media[3], mapOf(4 to 5, 3 to 4)).single()
        assertEquals("海边的一天", story.title)
        assertEquals(86, story.shots.size)
        assertEquals(12, story.recommended.size)
        assertEquals(setOf(3), story.recommended.intersect((1..6).toSet()))
        assertEquals(6, story.series.getValue(1).size)
        val edit = HighlightDraft(story)
        val initial = story.shots[2]
        assertTrue(initial.reason.contains("收藏"))
        edit.inspect(initial, story.shots)
        assertTrue(edit.comparison!!.series)
        assertEquals(2, edit.comparison!!.index)
        val changed = story.replace(initial, story.shots[0], edit.selected)
        assertEquals(12, changed.size)
        assertEquals(changed, story.replace(story.shots[5], story.shots[0], edit.selected))
        assertTrue(1 in changed && 3 !in changed)
        assertEquals(changed, story.replace(story.shots[0], story.shots[8], changed))
        edit.update(changed)
        edit.undo()
        assertEquals(story.recommended, edit.selected)
        val event = story.event(edit.selected, story.title, true)
        assertFalse(event.getBoolean("share_allowed"))
        assertEquals(3, event.getInt("cover_media_id"))
        assertEquals("精选 · 海边的一天", event.getString("title"))
        assertEquals(12, event.ids("media_ids").size)
        assertTrue(story.event(changed, "家人的海边假期", true).getBoolean("share_allowed"))
        assertFalse(story.event(changed, "小记", false).getBoolean("share_allowed"))
        assertThrows(IllegalArgumentException::class.java) { story.event(emptySet(), "名称", true) }
        assertThrows(IllegalArgumentException::class.java) { story.event(setOf(900), "名称", true) }
        assertThrows(IllegalArgumentException::class.java) { story.event(changed, "   ", true) }
    }

    @Test fun separateActivitiesAndExcludeIncompleteEntries() {
        val early = (10..12).map { photo(it, time = "08:30:00") }
        val evening = (13..15).map { photo(it, time = "18:00:00", tags = listOf("生日")) }
        val secondDay = (16..18).map { photo(it, day = "2026-12-25") }
        val diary = Memory(json("kind" to "event", "id" to 101, "timeline_day" to early[0].day))
        val missing = Memory(json("kind" to "media", "id" to 102, "timeline_day" to early[0].day))
        val stories = SmartStory.stories(early + evening + secondDay + diary + missing)
        assertEquals(listOf("海边的一天", "生日快乐", "海边的一天"), stories.map { it.title })
        assertTrue(stories.all { it.shots.size == 3 })
        val trip = (19..21).map { photo(it, time = "09:00:00") }
        (early + trip).forEach { it.raw.put("latitude", if (it.id <= 12) 30.0 else 31.0).put("longitude", 120.0) }
        assertEquals(2, SmartStory.stories(trip + early).size)
        assertTrue(SmartStory.stories(early.take(2)).isEmpty())
    }

    @Test fun retainPortraitGroupAndSceneryFromTheSamePlace() {
        val photos = (7..24).map { id ->
            photo(id, tags = listOf("海边", listOf("风景", "宝宝特写", "全家福").getOrNull(id - 7).orEmpty()))
        }
        val story = SmartStory.stories(photos).single()
        val subjects = story.shots.filter { it.id in story.recommended }.mapNotNull { it.composition }
        assertEquals(setOf("风景", "宝宝特写", "合照"), subjects.toSet())
    }

    @Test fun clarityAndLiveMotionMatter() {
        val photos = listOf(photo(7, hash = "pair"), photo(8, hash = "pair"), photo(9))
        val story = SmartStory.stories(photos, mapOf(7 to 2, 8 to 5)).single()
        assertEquals(setOf(8, 9), story.recommended)
        assertEquals("画面清晰", story.shots[1].reason)
        val live = (7..9).map { photo(it, hash = "same", type = "live_photo", live = "m$it") }
        assertEquals(3, SmartStory.stories(live).single().recommended.size)
        val incomplete = (7..9).map { photo(it, hash = "same", type = "live_photo") }
        assertEquals(3, SmartStory.stories(incomplete).single().recommended.size)
    }
}
