package family.yearly.app

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DiaryEntryTest {
    private val source = Destination("event-edit", ids = linkedSetOf(8, 3), day = "2025-02-01",
        collection = listOf(Memory(json("id" to 8, "child_ids" to setOf(1, 2)))))

    @Test fun localDraftKeepsVisibilityAndExplicitEmptyFields() {
        val initial = DiaryEntry.from(JSONObject(), source, saved = false)
        assertEquals(true, initial.share)
        assertEquals(8, initial.cover)
        assertEquals("2025-02-01T12:00:00", initial.start)
        assertEquals(setOf(1, 2), initial.children)
        for (visibility in listOf(true, false)) {
            val changed = initial.copy(title = "周末", content = "一起看海", start = "", end = "2025-02-02T09:45:00",
                share = visibility, children = emptySet(), mediaIds = emptySet(), cover = null)
            val restored = DiaryEntry.from(JSONObject(changed.payload().toString()), source, saved = true)
            assertEquals(changed, restored)
            assertEquals(visibility, restored.payload().getBoolean("share_allowed"))
        }
    }

    @Test fun attachmentOrderAndCoverAreRecheckedWithoutAddingOriginalSelectionBack() {
        val draft = DiaryEntry.from(JSONObject(), source, saved = false)
            .copy(mediaIds = linkedSetOf(13, 8, 2), cover = 13, share = false)
        val restored = DiaryEntry.from(JSONObject(draft.payload().toString()), source, saved = true)
        assertEquals(listOf(13, 8, 2), restored.mediaIds.toList())
        assertEquals(13, restored.cover)
        val reduced = restored.restrictTo(setOf(2, 3, 8), setOf(1))
        assertEquals(listOf(8, 2), reduced.mediaIds.toList())
        assertEquals(setOf(1), reduced.children)
        assertNull(reduced.cover)
        assertFalse(reduced.payload().getBoolean("share_allowed"))
    }

    @Test fun textAloneNeverSelectsAVisibility() {
        val unresolved = DiaryEntry.from(json("title" to "海边"), source, saved = true)
        assertEquals("海边", unresolved.title)
        assertNull(unresolved.share)
        assertNull(DiaryEntry.from(unresolved.payload(), source, saved = true).share)
    }
}
