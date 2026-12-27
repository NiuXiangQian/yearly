package family.yearly.app

import org.junit.Assert.*
import org.junit.Test

class UploadResultTest {
    private fun item(number: Int, batch: String = "same", phase: String = "complete", confirmation: Int = 1) =
        UploadItem(number.toString(), "https://family.invalid", 9, "source", "item.jpg", "image/jpeg",
            phase = phase, batch = batch, confirmed = true, mediaId = 100 + number, inUploadBatch = true,
            notificationBatch = UploadNotificationBatch("group" + confirmation, 2),
            confirmation = UploadConfirmation("group" + confirmation, confirmation.toLong()))

    @Test fun separateConfirmationsRemainAfterNotificationAndRestart() {
        for (label in listOf("", "same")) {
            val first = listOf(item(1, label), item(2, label))
            val second = item(3, label, confirmation = 2)
            val pending = first + second.copy(phase = "uploading")
            assertEquals(setOf(101, 102), UploadResult.settled(pending, false).single().successful)
            val restored = (first + second).map { UploadItem.parse(it.copy(notificationBatch = null).serialize()) }
            val results = UploadResult.settled(restored, false)
            assertEquals(listOf(2, 1), results.map { it.number })
            assertEquals(listOf(listOf(103), listOf(101, 102)), results.map { it.successful.toList() })
            val retried = restored.map { it.copy(inUploadBatch = it.mediaId == 102) }
            assertEquals(listOf(101, 102), UploadResult.settled(retried, false).single().successful.toList())
            val current = restored.map { it.copy(inUploadBatch = it.mediaId == 103) }
            assertEquals(setOf(103), UploadResult.settled(current, false).single().successful)
        }
    }

    @Test fun onlyVisibleSuccessesAndFailuresFromThisConfirmation() {
        val hidden = item(2).copy(fields = json("share_allowed" to false))
        val entries = listOf(item(1), hidden, item(3, phase = "failed"), item(4, phase = "cancelled"),
            item(5, phase = "skipped"), item(6, phase = "failed", confirmation = 2),
            item(7).copy(historyCleared = true))
        val results = UploadResult.settled(entries, false)
        assertEquals(listOf("6"), results[0].failed)
        assertTrue(results[0].successful.isEmpty())
        assertEquals(listOf("3"), results[1].failed)
        assertEquals(1, results[1].cancelled)
        assertEquals(1, results[1].skipped)
        assertEquals(1, results[1].adminsOnly)
        assertEquals(setOf(101), results[1].successful)
        assertEquals(setOf(101, 102), UploadResult.settled(entries, true)[1].successful)
    }
}
