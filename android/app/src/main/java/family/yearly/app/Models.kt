package family.yearly.app

import java.time.LocalDate
import java.time.LocalDateTime
import java.time.Period
import java.time.ZoneId
import java.time.ZoneOffset
import kotlin.math.ceil
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

fun JSONObject.text(key: String, fallback: String = ""): String =
    if (isNull(key)) fallback else optString(key, fallback)

fun JSONObject.optionalInt(key: String): Int? = if (isNull(key)) null else getInt(key)

fun JSONObject.objects(key: String): List<JSONObject> = optJSONArray(key)?.objects().orEmpty()

fun JSONArray.objects(): List<JSONObject> = (0 until length()).map { getJSONObject(it) }

fun JSONObject.ids(key: String): Set<Int> =
    optJSONArray(key)
        ?.let { array -> (0 until array.length()).map { array.getInt(it) }.toSet() }
        .orEmpty()

fun JSONObject.strings(key: String): List<String> =
    optJSONArray(key)
        ?.let { array -> (0 until array.length()).map { array.getString(it) } }
        .orEmpty()

fun json(vararg fields: Pair<String, Any?>): JSONObject =
    JSONObject().apply {
        fields.forEach { (key, value) ->
            put(
                key,
                when (value) {
                    null -> JSONObject.NULL
                    is Collection<*> -> JSONArray(value)
                    else -> value
                },
            )
        }
    }

class ApiFailure(val status: Int, message: String, val objectStore: Boolean = false) :
    Exception(message)

data class Account(
    val id: Int,
    val username: String,
    val role: String,
    val csrf: String,
    val nickname: String = "",
    val familyProfileId: Int? = null,
) {
    val displayName get() = nickname.ifBlank { username }

    val admin
        get() = role == "admin"

    val canWrite
        get() = role in listOf("admin", "member")

    val roleLabel
        get() =
            when (role) {
                "admin" -> "管理员"
                "member" -> "普通账户"
                else -> "只读访客"
            }

    fun canEdit(row: JSONObject): Boolean =
        admin ||
            (role == "member" &&
                if (row.has("can_edit")) row.optBoolean("can_edit")
                else (row.optionalInt("owner_id") ?: row.optionalInt("created_by")) == id)

    companion object {
        fun parse(row: JSONObject) =
            Account(
                row.getInt("id"),
                row.text("username"),
                row.getString("role"),
                row.getString("csrf_token"),
                row.text("nickname"),
                row.optionalInt("family_profile_id"),
            )
    }
}

data class Profile(val raw: JSONObject) {
    val id = raw.getInt("id")
    val name = raw.getString("name")
    val label = raw.text("nickname").ifBlank { name }
    val type = raw.text("profile_type", "child")
    val description = raw.text("description")
    val birthday = raw.text("birthday")
    val avatar = raw.optionalInt("avatar_media_id")
    val summary: String
        get() =
            listOf(
                    when (type) {
                        "pet" -> "宠物"
                        "person" -> "家人"
                        else -> "孩子"
                    },
                    raw.text("relationship"),
                    raw.text("species"),
                    raw.text("breed"),
                    if (raw.text("status") == "archived") "已归档" else "",
                )
                .filter { it.isNotBlank() }
                .distinct()
                .joinToString(" · ")

    fun age(day: String): String {
        if (!raw.optBoolean("growth_enabled", true) || birthday.isBlank() || day == "日期未知")
            return ""
        val start = runCatching { LocalDate.parse(birthday) }.getOrNull() ?: return ""
        val end = runCatching { LocalDate.parse(day) }.getOrNull() ?: return ""
        if (end < start) return ""
        val age = Period.between(start, end)
        return if (age.years > 0) "${age.years}岁${age.months}个月" else "${age.months}个月${age.days}天"
    }
}

data class MediaFile(
    val id: Int,
    val role: String,
    val name: String,
    val mime: String,
    val size: Long,
    val sha256: String,
    val crc64: String,
) {
    companion object {
        fun parse(row: JSONObject) =
            MediaFile(
                row.getInt("id"),
                row.text("file_role"),
                row.text("original_filename"),
                row.text("mime_type"),
                row.getLong("file_size"),
                row.text("sha256"),
                row.text("crc64"),
            )
    }
}

data class Memory(val raw: JSONObject) {
    val id = raw.getInt("id")
    val kind = raw.text("kind", "media")
    val key = "$kind-$id"
    val title = raw.text("title")
    val label = title.ifBlank { raw.text("batch_name").ifBlank { "珍藏的瞬间" } }
    val uploader = raw.text("owner_name").ifBlank { "未记录" }
    val type = raw.text("media_type", "photo")
    val videoDuration = if (type == "video" && !raw.isNull("duration_ms")) {
        val seconds = raw.getLong("duration_ms") / 1000
        if (seconds >= 3600) "%d:%02d:%02d".format(seconds / 3600, (seconds / 60) % 60, seconds % 60)
        else "%d:%02d".format(seconds / 60, seconds % 60)
    } else null
    val adminOnly = raw.optBoolean("admin_only") || !raw.optBoolean("share_allowed", true) || raw.optBoolean("batch_hidden")
    val sharingLocked = adminOnly || !raw.optBoolean("link_share_allowed", true) || !raw.optBoolean("batch_share_allowed", true)
    val day =
        listOf("timeline_day", "timeline_date", "taken_at_local", "start_at")
            .firstNotNullOfOrNull { raw.text(it).takeIf(String::isNotBlank) }
            ?.take(10) ?: "日期未知"
    val uploadedAt =
        raw.text("uploaded_at").takeIf(String::isNotBlank)?.let { timestamp ->
            LocalDateTime.parse(timestamp.removeSuffix("Z"))
                .atOffset(ZoneOffset.UTC)
                .atZoneSameInstant(ZoneId.systemDefault())
        }
    val uploadedDay = uploadedAt?.toLocalDate()?.toString() ?: "日期未知"
    val previewDateTime = raw.text("corrected_taken_at_local").ifBlank { raw.text("taken_at_local") }
        .takeIf { !raw.optBoolean("time_unknown") && it.length >= 19 }
        ?.take(19)?.replace('T', ' ') ?: day
    val files = raw.objects("files").map(MediaFile::parse)
    val primary = files.firstOrNull { it.role == "original" }
    val motion = files.firstOrNull { it.role == "live_video" }
    val children = raw.objects("children").map(::Profile)
    internal val childAges: List<Pair<Int, DayAge>>
        get() {
            if (kind != "media" || raw.optBoolean("time_unknown")) return emptyList()
            return children.mapNotNull { child ->
                val profile = child.raw
                val isChild = child.type == "child" || (child.type == "person" && profile.text("relationship") == "孩子")
                val age = profile.text("age").trim()
                if (!isChild || age.isEmpty() || !profile.optBoolean("growth_enabled", true) ||
                    profile.text("status") == "deleted") null
                else child.id to DayAge(child.label.trim(), age)
            }
        }
    val childIds = raw.ids("child_ids").ifEmpty { children.map { it.id }.toSet() }
    val folder = raw.optionalInt("folder_id")
}

data class DayAge(val name: String, val age: String) {
    val caption get() = name + " " + age.replace(" ", "")

    companion object {
        /** Group the original exposures, before folding bursts or limiting the day to three rows. */
        fun summarize(items: List<Memory>): List<DayAge> {
            data class Sample(val date: String, val value: DayAge)
            val periods = sortedMapOf<Int, Pair<Sample, Sample>>()
            for (item in items) {
                val date = item.raw.text("taken_at_local").take(10)
                if (date.isBlank()) continue
                for ((id, child) in item.childAges) {
                    val sample = Sample(date, child)
                    val period = periods[id]
                    when {
                        period == null -> periods[id] = sample to sample
                        date < period.first.date -> periods[id] = sample to period.second
                        date > period.second.date -> periods[id] = period.first to sample
                    }
                }
            }
            return periods.values.map { (start, end) ->
                if (start.value.age == end.value.age) start.value
                else start.value.copy(age = start.value.age + "至" + end.value.age)
            }
        }
    }
}

internal fun JSONObject.splitDayAges(): Map<String, List<DayAge>> {
    val days = optJSONObject("split_day_ages") ?: return emptyMap()
    return days.keys().asSequence().associateWith { day ->
        days.objects(day).map { DayAge(it.getString("name"), it.getString("age")) }
    }
}

data class TimelinePage(
    val items: List<Memory>,
    val total: Int,
    val next: String?,
    val previous: String?,
    val dates: List<String>,
    val sharing: Map<String, Boolean>,
    val splitDayAges: Map<String, List<DayAge>>,
) {
    companion object {
        fun parse(row: JSONObject): TimelinePage {
            val sharing = row.optJSONObject("day_sharing")
            return TimelinePage(
                row.objects("items").map(::Memory),
                row.getInt("total"),
                row.text("next_cursor").ifBlank { null },
                row.text("previous_cursor").ifBlank { null },
                row.strings("dates"),
                sharing?.keys()?.asSequence()?.associateWith { sharing.getBoolean(it) }.orEmpty(),
                row.splitDayAges(),
            )
        }
    }
}

data class MediaResource(
    val url: String?,
    val status: String,
    val message: String,
    val mime: String,
) {
    companion object {
        fun parse(row: JSONObject) =
            MediaResource(
                row.text("url").ifBlank { null },
                row.text("status"),
                row.text("message"),
                row.text("mime_type"),
            )
    }
}

fun byteLabel(bytes: Long): String =
    android.text.format.Formatter.formatShortFileSize(YearlyApplication.instance, bytes)

/** Space the days with memories evenly, including when their calendar dates are far apart. */
class TimelineScale(val days: List<String>) {
    companion object {
        // Unloaded dates remain candidates until the regular anchor request checks them.
        fun yearTarget(days: List<String>, day: String, diaryOnly: (String) -> Boolean): String {
            if (!diaryOnly(day)) return day
            val year = day.take(4)
            return days.asSequence().filter { it > day && it.startsWith(year) }.sorted()
                .firstOrNull { !diaryOnly(it) } ?: day
        }

        fun orderedDays(dates: List<String>, loaded: Set<String>, ascending: Boolean): List<String> {
            val sorted = (dates.toSet() + loaded).filter {
                it.length == 10 && runCatching { LocalDate.parse(it) }.isSuccess
            }.sorted()
            return if (ascending) sorted else sorted.asReversed()
        }
    }

    private val indices = days.withIndex().associate { (index, day) -> day to index }
    private val span = days.lastIndex.coerceAtLeast(1).toDouble()

    private val positions = trackPositions()

    // Only redistribute crowded years. Keep each date reachable between year starts.
    private fun trackPositions(): DoubleArray {
        val result = DoubleArray(days.size) { it / span }
        if (days.isEmpty() || days.first().take(4) == days.last().take(4)) return result
        val ascending = days.first() < days.last()
        val starts = days.indices.filterTo(mutableListOf()) { i ->
            val earlier = if (ascending) i - 1 else i + 1
            earlier !in days.indices || days[i].take(4) != days[earlier].take(4)
        }
        if (starts.zipWithNext().none { (a, b) -> (b - a) * 6 < span }) return result
        if (starts.first() != 0) starts.add(0, 0)
        if (starts.last() != days.lastIndex) starts.add(days.lastIndex)
        starts.zipWithNext().forEachIndexed { section, (a, b) ->
            for (i in a until b) result[i] = (section + (i - a).toDouble() / (b - a)) / starts.lastIndex
        }
        return result
    }

    fun ratio(day: String): Double = indices[day]?.let { positions[it] } ?: 0.0

    fun nearest(ratio: Double): String {
        val match = positions.binarySearch(ratio.coerceIn(0.0, 1.0))
        if (match >= 0) return days[match]
        val next = (-match - 1).coerceIn(days.indices)
        return if (next > 0 && ratio - positions[next - 1] <= positions[next] - ratio) days[next - 1] else days[next]
    }

    fun markers(heightDp: Float, spacing: Float = 44f): List<String> {
        if (days.size <= 2) return days
        val step = ceil(spacing * span / heightDp.coerceAtLeast(1f)).toInt().coerceAtLeast(1)
        val count = (days.lastIndex / step + 1).coerceIn(2, days.size)
        return List(count) { days[(it * span / (count - 1)).roundToInt()] }
    }

    data class Label(val day: String, val title: String, val position: Float, val prefix: String)

    fun labels(heightDp: Float): List<Label> {
        if (days.isEmpty() || heightDp <= 0) return emptyList()
        val length = when {
            days.first().take(4) != days.last().take(4) -> 4
            days.first().take(7) != days.last().take(7) -> 7
            else -> 10
        }
        val result = mutableListOf<Label>()
        var start = 0
        while (start < days.size) {
            val day = days[start]
            val prefix = day.take(length)
            var end = start + 1
            while (end < days.size && days[end].startsWith(prefix)) end++
            val title = when (length) {
                4 -> prefix
                7 -> prefix.takeLast(2) + "月"
                else -> prefix.takeLast(2) + "日"
            }
            // On a compressed date rail the year starts at its earliest day, even in reverse order.
            val anchor = if (length == 4 && days.first() > days.last()) end - 1 else start
            val position = if (length == 4) positions[anchor].toFloat()
                else ((start + end - 1) / (2 * span)).toFloat()
            start = end
            if (result.isNotEmpty() && (position - result.last().position) * heightDp < 40f) {
                if (end != days.size || result.size == 1) continue
                result.removeAt(result.lastIndex)
            }
            result.add(Label(days[anchor], title, position, prefix))
        }
        return result
    }
}
