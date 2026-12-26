package family.yearly.app

import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.abs
import org.json.JSONObject

/** The detector's selection key is part of a pet's identity. Never confirm a stale array position. */
internal data class PendingSubject(val media: Memory, val row: JSONObject, val pet: Boolean) {
    val key = if (pet) "pet-${media.id}-${row.getInt("index")}-${row.getString("selection_key")}" else "face-${row.getInt("id")}"
    val candidates = row.objects("candidates")
    val profile = candidates.firstOrNull()?.optionalInt("child_id")
    val pending = row.isNull("child_id") && !row.optBoolean("ignored")
    val thumbnail = row.text("thumbnail")
    val box: List<Float>? = row.optJSONArray("box")?.takeIf { !pet && it.length() == 4 }?.let { coordinates ->
        List(4) { coordinates.optDouble(it).toFloat() }.takeIf { values -> values.all { it in 0f..1f } }
    }

    fun eligible(profile: Profile) = if (pet) profile.type == "pet" && profile.raw.text("species") == "狗" else profile.type != "pet"

    fun cluster(): String? {
        if (!pending) return null
        val score = candidates.firstOrNull()?.optDouble("similarity", 0.0)
        val margin = score?.minus(candidates.getOrNull(1)?.optDouble("similarity", 0.0) ?: 0.0)
        val threshold = if (pet) .84 else .65
        if (score != null && (score < threshold || (margin ?: 0.0) < .08)) return null
        if (pet) return if (profile == null || media.day == "日期未知") null else "dog-${media.day}-$profile"
        return row.optionalInt("review_group_id")?.let { "face-$it-${profile ?: 0}" }
    }
}

internal data class SubjectGroups(val groups: List<List<PendingSubject>>, val singles: List<PendingSubject>)

internal fun organizeSubjects(subjects: List<PendingSubject>): SubjectGroups {
    val buckets = linkedMapOf<String, MutableList<PendingSubject>>()
    val pending = subjects.filter { it.pending }.distinctBy { it.key }
    pending.forEach { item ->
        val key = item.cluster() ?: return@forEach
        val group = buckets.getOrPut(key) { mutableListOf() }
        if (group.size < 24 && group.none { it.media.id == item.media.id }) group.add(item)
    }
    val groups = buckets.values.filter { it.size > 1 }
    val grouped = groups.flatten().mapTo(mutableSetOf()) { it.key }
    return SubjectGroups(groups, pending.filterNot { it.key in grouped })
}

internal fun pendingRequest(chosen: List<PendingSubject>, profile: Profile, current: List<PendingSubject>): Pair<String, JSONObject> {
    val pending = current.filter { it.pending }.mapTo(mutableSetOf()) { it.key }
    require(chosen.size in 1..24 && chosen.map { it.media.id }.distinct().size == chosen.size &&
        chosen.all { it.key in pending && it.eligible(profile) && it.pending }) { "识别结果有变化，请刷新后再核对。" }
    val body = json("child_id" to profile.id)
    return if (chosen[0].pet) {
        val targets = chosen.map { json("media_id" to it.media.id, "index" to it.row.getInt("index"),
            "selection_key" to it.row.getString("selection_key")) }
        "/pets/review/confirm-group" to body.put("targets", org.json.JSONArray(targets))
    } else {
        "/faces/review/confirm-group" to body.put("face_ids", org.json.JSONArray(chosen.map { it.row.getInt("id") }.sorted()))
    }
}

internal data class HighlightShot(val media: Memory, val group: Int, val scene: String?, val composition: String?, val score: Int, val reason: String) {
    val id get() = media.id
}

internal data class SmartStory(val day: String, val title: String, val shots: List<HighlightShot>, val recommended: Set<Int>) {
    val id = shots.first().id
    val series by lazy { shots.groupBy { it.group } }
    fun replace(initial: HighlightShot, replacement: HighlightShot, selected: Set<Int>): Set<Int> {
        if (initial.group != replacement.group) return selected
        val prior = if (initial.id in selected) initial.id else series[initial.group]?.singleOrNull { it.id in selected }?.id
        return (if (prior != null) selected - prior else selected) + replacement.id
    }

    fun event(selected: Set<Int>, name: String, allowSharing: Boolean): JSONObject {
        val entries = shots.filter { it.id in selected }
        val title = PREFIX + name.trim()
        require(name.isNotBlank() && title.codePointCount(0, title.length) <= 255 &&
            selected.size in 1..1000 && entries.size == selected.size) { "请填写精选名称，并选择 1 至 1000 项。" }
        val start = entries.firstNotNullOfOrNull {
            it.media.raw.text("taken_at_local").takeIf { date ->
                !it.media.raw.optBoolean("time_unknown") && date.startsWith(day) && date.length >= 19
            }?.take(19)
        } ?: "${day}T00:00:00"
        return json("title" to title, "start_at" to start, "content" to "", "media_ids" to entries.map { it.id },
            "cover_media_id" to entries.first().id, "share_allowed" to (allowSharing && entries.none { it.media.sharingLocked }))
    }

    companion object {
        const val PREFIX = "精选 · "
        private val scenes = listOf(
            "海边" to listOf("海滩", "沙滩", "海边", "大海", "海岸", "海水"),
            "生日" to listOf("生日", "吹蜡烛"), "春节" to listOf("春节", "过年", "除夕"),
            "动物园" to listOf("动物园"), "公园" to listOf("公园", "草坪", "草地"),
            "游乐园" to listOf("游乐场", "游乐园", "乐园"), "露营" to listOf("露营", "帐篷"),
            "雪地" to listOf("下雪", "雪地", "雪人"), "餐桌" to listOf("美食", "聚餐", "餐厅", "晚餐"),
            "家里" to listOf("客厅", "卧室", "家中", "家里"),
        )

        fun label(item: Memory): String? {
            val text = (item.raw.strings("tags") + listOf(item.title, item.raw.text("batch_name"), item.raw.text("location_name"),
                item.raw.text("remark"))).joinToString(" ")
            return scenes.firstOrNull { (_, keys) -> keys.any { text.contains(it) } }?.first
        }

        private fun seconds(m: Memory): Int? {
            val time = m.raw.text("taken_at_local")
            if (m.raw.optBoolean("time_unknown") || time.length < 19) return null
            return runCatching { java.time.LocalTime.parse(time.substring(11, 19)).toSecondOfDay() }.getOrNull()
        }

        private fun separates(a: Memory, b: Memory): Boolean {
            val previous = seconds(a) ?: return false
            val next = seconds(b) ?: return false
            val delta = next - previous
            if (delta >= 4 * 3600 || a.raw.text("taken_at_local").take(10) != b.raw.text("taken_at_local").take(10)) return true
            if (delta < 1200) return false
            val lat1 = a.raw.optDouble("latitude")
            val lat2 = b.raw.optDouble("latitude")
            val dx = (b.raw.optDouble("longitude") - a.raw.optDouble("longitude")) * cos((lat1 + lat2) * Math.PI / 360)
            if (hypot(lat2 - lat1, dx) * 111 > 22) return true
            return delta >= 5400 && label(a) != null && label(b) != null && label(a) != label(b)
        }

        fun stories(items: List<Memory>, clarity: Map<Int, Int> = emptyMap()): List<SmartStory> {
            val days = items.filter { it.kind == "media" && it.primary != null && it.day != "日期未知" }.distinctBy { it.id }
                .groupBy { it.day }.toSortedMap(reverseOrder())
            return days.flatMap { (day, photos) ->
                val parts = mutableListOf<MutableList<Memory>>()
                photos.sortedWith(compareBy<Memory> { it.raw.text("taken_at_local") }.thenBy { it.id }).forEach { item ->
                    if (parts.isEmpty() || separates(parts.last().last(), item)) parts.add(mutableListOf())
                    parts.last().add(item)
                }
                parts.asReversed().filter { it.size >= 3 }.map { build(day, it, clarity) }
            }
        }

        private fun build(day: String, items: List<Memory>, clarity: Map<Int, Int>): SmartStory {
            val digests = mutableMapOf<String, Int>()
            val shots = mutableListOf<HighlightShot>()
            for (item in items) {
                val previous = shots.lastOrNull()
                val stack = item.raw.text("capture_stack")
                var group = if (previous != null && item.type == "photo" && previous.media.type == "photo" && stack.isNotBlank()
                    && previous.media.raw.text("capture_stack") == stack) previous.group else item.id
                val hash = item.primary?.sha256.orEmpty()
                val motion = item.motion?.sha256.orEmpty()
                if (hash.isNotEmpty() && (item.type != "live_photo" || motion.isNotBlank())) {
                    group = digests.getOrPut("$hash:$motion") { group }
                }
                val favorite = item.raw.optBoolean("is_favorite")
                val people = item.childIds.size
                val tags = item.raw.strings("tags").joinToString(" ")
                val composition = when {
                    people > 1 || "合照" in tags || "全家福" in tags -> "合照"
                    item.children.any { it.type == "child" || (it.type == "person" && it.raw.text("relationship") == "孩子") } ||
                        "宝宝" in tags -> if ("特写" in tags) "宝宝特写" else "孩子"
                    item.children.any { it.type == "pet" } -> "宠物"
                    listOf("风景", "全景", "日落", "晚霞", "远景").any { it in tags } -> "风景"
                    "特写" in tags -> "特写"
                    else -> null
                }
                val clear = clarity[item.id] ?: 3
                val smile = item.raw.strings("tags").any { tag -> listOf("微笑", "大笑", "笑容").any { it in tag } }
                val score = clear * 10 + (if (favorite) 32 else 0) + minOf(people, 3) * 3 + (if (smile) 6 else 0) +
                    (if (minOf(item.raw.optInt("width"), item.raw.optInt("height")) >= 1080) 2 else 0)
                val reason = when {
                    favorite -> "你收藏过这张"
                    clear >= 4 && smile -> "有笑容，画面清晰"
                    clear >= 4 -> "画面清晰"
                    smile -> "记录了笑容"
                    people > 1 -> "关联了多位家人或宠物"
                    composition != null -> "保留这组里的$composition"
                    people == 1 -> "已关联家人或宠物"
                    else -> "保留这一段的画面"
                }
                shots.add(HighlightShot(item, group, label(item), composition, score, reason))
            }
            fun most(values: List<String>): String? = values.groupingBy { it }.eachCount().entries
                .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).firstOrNull()?.key
            val scene = most(shots.mapNotNull { it.scene })
            val theme = most(items.map { it.raw.text("location_name").trim() }.filter { it.length in 1..16 }) ?: scene
            val title = if (scene == "生日") "生日快乐" else if (theme == null) "一起的时光" else "${theme}的一天"
            val winners = shots.groupBy { it.group }.values.map { group ->
                group.maxWith(compareBy<HighlightShot> { it.score }.thenBy { -it.id })
            }
            val count = minOf(winners.size, 12, maxOf(3, ceil(shots.size / 6.0).toInt()))
            val order = shots.mapIndexed { index, shot -> shot.id to index }.toMap()
            val chosen = mutableSetOf<Int>()
            val occupied = mutableSetOf<Int>()
            val people = mutableSetOf<Int>()
            val visited = mutableSetOf<String>()
            val compositions = mutableSetOf<String>()
            repeat(count) {
                fun rank(shot: HighlightShot): Int {
                    val i = order.getValue(shot.id)
                    val gap = occupied.minOfOrNull { abs(it - i) } ?: 0
                    val distance = minOf(24, gap * count * 2 / shots.size)
                    val variety = if (shot.media.childIds.any { it !in people }) 10 else 0
                    val sceneBonus = if (shot.scene != null && shot.scene !in visited) 8 else 0
                    val subjectBonus = if (shot.composition != null && shot.composition !in compositions) 16 else 0
                    return shot.score + distance + variety + sceneBonus + subjectBonus
                }
                val pick = winners.filterNot { it.id in chosen }
                    .maxWith(compareBy<HighlightShot> { rank(it) }.thenBy { -order.getValue(it.id) })
                chosen += pick.id
                people += pick.media.childIds
                pick.scene?.let { visited += it }
                pick.composition?.let { compositions += it }
                occupied.add(order.getValue(pick.id))
            }
            return SmartStory(day, title, shots, chosen)
        }
    }
}
