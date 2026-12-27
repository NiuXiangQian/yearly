package family.yearly.app

import org.json.JSONObject

/** One set of editable fields for a local draft and the eventual event write. */
internal data class DiaryEntry(
    val title: String,
    val content: String,
    val start: String,
    val end: String,
    val children: Set<Int>,
    val mediaIds: Set<Int>,
    val cover: Int?,
    val share: Boolean?,
    val prefix: String,
) {
    val titleLength: Int get() = (prefix + title).let { it.codePointCount(0, it.length) }

    fun payload(): JSONObject = json(
        "title" to prefix + title, "content" to content,
        "start_at" to start.ifBlank { null }, "end_at" to end.ifBlank { null },
        "child_ids" to children, "media_ids" to mediaIds,
        "cover_media_id" to cover, "share_allowed" to share,
    )

    fun restrictTo(media: Set<Int>, profiles: Set<Int>) = copy(
        children = children.intersect(profiles),
        mediaIds = mediaIds.intersect(media),
        cover = cover?.takeIf { it in media && it in mediaIds },
    )

    companion object {
        fun from(data: JSONObject, destination: Destination, saved: Boolean): DiaryEntry {
            val title = data.text("title")
            val prefix = if (destination.item != null && title.startsWith(SmartStory.PREFIX)) SmartStory.PREFIX else ""
            val ids = if (data.has("media_ids")) data.ids("media_ids") else destination.ids
            return DiaryEntry(
                title.removePrefix(prefix), data.text("content"),
                if (data.has("start_at")) data.text("start_at")
                else destination.day.takeIf(String::isNotBlank)?.let { it + "T12:00:00" }.orEmpty(),
                data.text("end_at"),
                if (data.has("child_ids")) data.ids("child_ids") else destination.collection.flatMap { it.childIds }.toSet(),
                ids,
                if (data.has("cover_media_id")) data.optionalInt("cover_media_id") else ids.firstOrNull(),
                if (saved) data.opt("share_allowed") as? Boolean else data.optBoolean("share_allowed", true),
                prefix,
            )
        }
    }
}
