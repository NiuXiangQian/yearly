package family.yearly.app

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.LocalDateTime

class AlbumNavigationTest {
    @Test fun favoritesKeepPinOrderAndSeparateItemsFromTheirArchiveDay() {
        val latestPin = photo(2, 1, day = "2026-09-30")
        val earlierPin = photo(4, 3)
        val rows = listOf(latestPin, earlierPin, photo(1, 0), photo(3, 2, day = "2026-09-30"))
        rows.take(2).forEach { it.raw.put("is_pinned", true) }
        val groups = albumGroups(rows, inbox = false, recent = false, favorites = true)
        assertEquals(listOf("pinned", "2026-10-01", "2026-09-30"), groups.map { it.key })
        assertEquals(rows, groups.flatMap { it.items })
        assertEquals(2, albumGroups(rows, inbox = false, recent = false).size)
        latestPin.raw.put("is_pinned", false)
        assertEquals(listOf(earlierPin), albumGroups(rows, false, false, favorites = true).first().items)
    }

    @Test fun searchMergesByKindKeepsTheFirstSlotAndUsesTheConfirmedVideoTime() {
        val media = photo(1, 0)
        val diary = Memory(json("kind" to "event", "id" to 1, "title" to "海边日记"))
        val timed = Memory(json("kind" to "media", "id" to 1, "search_hit_seconds" to 4.5))
        val stream = photo(2, 1)
        val words = listOf(media, diary)
        val first = mergeSearchHits(emptyList(), words, emptyList())
        val arrived = mergeSearchHits(first, words, listOf(stream, timed))
        assertEquals(listOf("media-1", "event-1", "media-2"), arrived.map { it.key })
        assertEquals(4.5, arrived.first().raw.getDouble("search_hit_seconds"), 0.01)
        assertEquals(listOf("media-1", "event-1"), mergeSearchHits(arrived, words, listOf(timed)).map { it.key })
        assertEquals(listOf("event-1"), mergeSearchHits(arrived, words, emptyList(), setOf("media-1")).map { it.key })
    }

    @Test fun distinguishUntouchedNotificationDefaultFromManualOptOut() {
        assertTrue(FamilyAlerts.isUntouchedDefault(storedOff = true, channelExists = false))
        assertFalse(FamilyAlerts.isUntouchedDefault(storedOff = true, channelExists = true))
        assertFalse(FamilyAlerts.isUntouchedDefault(storedOff = false, channelExists = false))
        assertFalse(FamilyAlerts.isUntouchedDefault(storedOff = false, channelExists = true))
    }

    @Test fun confirmedBatchesHaveSeparateReceiptsAndCaptions() {
        val first = "e97be90e-1c0d-482d-87fe-38f2cebfd88f"
        val second = "e97be90e-1c0d-482d-87fe-38f2cebfd88a"
        val response = json("unread" to 33, "batches" to listOf(
            json("batch_id" to first, "last_id" to 130, "uploader" to "糖果的爸爸", "photos" to 30, "videos" to 0),
            json("batch_id" to second, "last_id" to 133, "uploader" to "妈妈", "photos" to 2, "videos" to 1),
        ))
        val alerts = FamilyAlerts.arrivals(response, 100)
        assertEquals(listOf("糖果的爸爸上传了 30 张照片", "妈妈上传了 2 张照片和 1 个视频"), alerts.map { it.caption })
        assertEquals(second, FamilyAlerts.arrivals(response, 130).single().id)
        assertTrue(FamilyAlerts.arrivals(response, 133).isEmpty())
        assertTrue(FamilyAlerts.arrivals(json("unread" to 5), 0).isEmpty())
        assertNull(FamilyAlerts.validId("$first&before=1"))
        val rows = listOf(photo(1, 0), photo(2, 1), photo(3, 22))
        rows[0].raw.put("upload_batch_id", first)
        rows[1].raw.put("upload_batch_id", second)
        rows[2].raw.put("upload_batch_id", second)
        rows.drop(1).forEach { it.raw.put("upload_batch_total", 42) }
        assertEquals(42, albumGroups(rows.takeLast(2), true, false).single().total)
        assertEquals(42, albumGroups(rows.takeLast(1), true, false).single().total)
        assertEquals(listOf(1, 2), albumGroups(rows, true, false).map { it.items.size })
    }

    @Test fun batchRestoresAcrossRetryAndSettlesOnlyAfterLastItem() {
        val group = UploadNotificationBatch(java.util.UUID.randomUUID().toString(), 3)
        val first = UploadItem("item", "album", 1, "source", "photo.jpg", "image/jpeg",
            phase = "complete", confirmed = true, requestStarted = true, notificationBatch = group)
        val retry = UploadItem.parse(first.copy(id = "two", phase = "uploading").serialize())
        val skipped = first.copy(id = "three", phase = "skipped")
        assertEquals(group, retry.notificationBatch)
        assertNull(group.completedCount(listOf(first, retry, skipped)))
        assertEquals(2, group.completedCount(listOf(first, retry.copy(phase = "complete"), skipped)))
        assertEquals(1, group.completedCount(listOf(first, retry.copy(phase = "cancelled"), skipped)))
    }

    private fun photo(id: Int, minutes: Long, owner: Int? = 7, batch: String = "海边", day: String = "2026-10-01"): Memory {
        val uploadTime = LocalDateTime.parse("2026-11-01T12:00:00").minusMinutes(minutes)
            .atZone(ZoneId.systemDefault()).withZoneSameInstant(ZoneOffset.UTC).toLocalDateTime()
        return Memory(JSONObject()
            .put("id", id).put("timeline_day", day).put("uploaded_at", uploadTime.toString())
            .put("notice_id", 100 + id).put("unread", true).put("owner_id", owner).put("batch_name", batch))
    }

    @Test
    fun groupOnlyConsecutiveUploadsWithOneOwnerBatchAndTenMinuteWindow() {
        val rows = listOf(photo(1, 0), photo(2, 10), photo(3, 11), photo(4, 12, owner = 5),
            photo(5, 13), photo(6, 14, batch = "假期"), photo(7, 14, owner = null), photo(8, 14, owner = null))
        val groups = albumGroups(rows, inbox = true, recent = false)
        assertEquals(listOf(2, 1, 1, 1, 1, 1, 1), groups.map { it.items.size })
        assertEquals(rows, groups.flatMap { it.items })
        assertEquals(groups.size, groups.map { it.key }.distinct().size)
    }

    @Test
    fun recentUsesLocalUploadDateWhileAlbumUsesArchiveDate() {
        val rows = listOf(photo(1, 0), photo(2, 1, day = "2026-01-01"), photo(3, 2, day = "2025-01-01"))
        assertEquals(listOf("2026-11-01"), albumGroups(rows, false, true).map { it.day })
        assertEquals(rows.map { it.day }, albumGroups(rows, false, false).map { it.day })
    }

    @Test
    fun standaloneRoutesUseTheirOwnPagingAndProfileScope() {
        val album = Destination("profile-album", ids = setOf(5), day = "2025-01-12")
        val mine = album.albumParameters(5, "page", true).toMap()
        assertEquals("true", mine["contains_me"])
        assertEquals("5", mine["expected_family_profile_id"])
        assertEquals("2025-01-12", mine["anchor_day"])
        assertEquals("page", mine["cursor"])
        assertEquals("true", mine["before"])
        val other = album.albumParameters(8, null, false).toMap()
        assertEquals("5", other["child_id"])
        assertFalse(other.containsKey("contains_me"))
        assertFalse(other.containsKey("cursor"))
        assertFalse(other.containsKey("before"))
        assertEquals("upload", Destination("recent").albumParameters(5, null, false).toMap()["date_basis"])
        assertEquals("true", Destination("favorites").albumParameters(5, null, false).toMap()["favorites_only"])
        assertEquals("22", Destination("archive", photo(22, 0)).albumParameters(null, null, false).toMap()["anchor_media_id"])
    }

    @Test
    fun markingViewedPhotosKeepsCurrentPagerAndDoesNotAffectAnotherRoute() {
        val first = Destination("inbox").album
        val second = Destination("inbox").album
        val page = listOf(photo(1, 1), photo(2, 2), photo(3, 3))
        first.filterUnread(true)
        first.preparePreview(page)
        first.markRead(listOf(101, 103))
        assertEquals(listOf(1, 2, 3), first.rows.map { it.id })
        assertEquals(listOf(false, true, false), first.rows.map { it.raw.getBoolean("unread") })
        assertTrue(second.rows.isEmpty())
        assertTrue(page.all { it.raw.getBoolean("unread") })
        first.filterUnread(false)
        assertTrue(first.rows.isEmpty())
    }

    @Test fun timelineShareCarriesOnlyRepresentableScope() {
        val profiles = listOf(Profile(json("id" to 1, "name" to "禾")), Profile(json("id" to 2, "name" to "满")),
            Profile(json("id" to 3, "name" to "球", "profile_type" to "pet")))
        val filter = TimelineFilter(people = setOf(2), year = 2024, end = "2024-02-29")
        val request = filter.shareInput()
        assertEquals("2024-01-01", request.start)
        assertEquals("2024-02-29", request.end)
        assertEquals(setOf(2), request.selected(profiles))
        assertTrue(request.selected(profiles.take(1)).isEmpty())
        assertEquals(setOf(1, 2), TimelineShareInput().selected(profiles))
        val complex = filter.copy(people = setOf(1, 3), matchAll = true, type = "video", byUpload = true).shareInput()
        assertEquals(setOf(1, 3), complex.selected(profiles))
        assertEquals(listOf("人物需同时出现", "媒体类型", "上传日期"), complex.omitted)
        assertNull(complex.start)
        assertNull(complex.end)
    }
}
