package family.yearly.app

import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal data class ReviewCursor(val people: Int? = null, val pets: Int? = null, val peopleDone: Boolean = false, val petsDone: Boolean = false)
internal data class SubjectCheck(val items: List<PendingSubject>, val index: Int, val preferred: Int? = null,
    val continuous: Boolean = true, val total: Int = items.size, val feedback: String = "")
internal data class ShotCheck(val shots: List<HighlightShot>, val initial: HighlightShot, val series: Boolean, val index: Int)

internal class HighlightDraft(val story: SmartStory) {
    var name by mutableStateOf(story.title)
    var selected by mutableStateOf(story.recommended)
        private set
    var previous by mutableStateOf<Set<Int>?>(null)
        private set
    var showAll by mutableStateOf(false)
    var comparison by mutableStateOf<ShotCheck?>(null)
    var saving by mutableStateOf(false)
    var error by mutableStateOf("")
    fun update(next: Set<Int>) {
        if (selected != next) { previous = selected; selected = next }
    }
    fun undo() { previous?.let { selected = it }; previous = null }
    fun inspect(shot: HighlightShot, visible: List<HighlightShot>) {
        val set = story.series.getValue(shot.group)
        val shots = if (set.size > 1) set else visible
        comparison = ShotCheck(shots, shot, set.size > 1, shots.indexOf(shot))
    }
}

/** Owned by a single navigation route. A trip to the original photo keeps the user's choices. */
internal class SmartOrganizationState {
    var profiles by mutableStateOf<List<Profile>>(emptyList())
    var subjects by mutableStateOf<List<PendingSubject>>(emptyList())
    private var faceCount by mutableIntStateOf(0)
    private var petCount by mutableIntStateOf(0)
    val count get() = faceCount + petCount
    var loading by mutableStateOf(false)
    var submitting by mutableStateOf(false)
    var error by mutableStateOf("")
    var notice by mutableStateOf("")
    var records by mutableStateOf(false)
    var skipped by mutableStateOf<Set<String>>(emptySet())
    var unchecked by mutableStateOf<Set<String>>(emptySet())
    var people by mutableStateOf<Map<String, Int>>(emptyMap())
    var review by mutableStateOf<SubjectCheck?>(null)
    private var before = ReviewCursor()
    private var next by mutableStateOf<ReviewCursor?>(null)
    private var history by mutableStateOf<List<ReviewCursor>>(emptyList())
    val canGoBack get() = history.isNotEmpty()
    val canGoNext get() = next != null

    var showStories by mutableStateOf(false)
    var draft by mutableStateOf<HighlightDraft?>(null)
    var stories by mutableStateOf<List<SmartStory>>(emptyList())
    var saved by mutableStateOf<List<Memory>>(emptyList())
    var loadingStories by mutableStateOf(false)
    var loadingHistory by mutableStateOf(false)
    var storyError by mutableStateOf("")
    var historyError by mutableStateOf("")
    var moreStories by mutableStateOf<String?>(null)
    var historyPage by mutableStateOf<Int?>(null)
    private var archive = emptyList<Memory>()
    private var justSaved: Memory? = null
    private var clarity = emptyMap<Int, Int>()

    fun back(close: () -> Unit) {
        when {
            submitting || draft?.saving == true -> return
            review != null -> { review = null; error = "" }
            draft?.comparison != null -> draft?.comparison = null
            draft != null -> draft = null
            showStories -> showStories = false
            else -> close()
        }
    }

    suspend fun loadQueue(model: AppModel, move: Int = 0) {
        if (loading || model.api.account.value?.admin != true) return
        val target = when (move) {
            1 -> next ?: return
            -1 -> history.lastOrNull() ?: return
            2 -> ReviewCursor()
            else -> before
        }
        val scope = model.api.scope
        loading = true
        error = ""
        try {
            coroutineScope {
                fun path(type: String, cursor: Int?) = "/$type/review?scope=pending&limit=12" + (cursor?.let { "&before=$it" } ?: "")
                val people = async { if (target.peopleDone) null else model.api.getObject(path("faces", target.people), true) }
                val animals = async { if (target.petsDone) null else model.api.getObject(path("pets", target.pets), true) }
                val family = model.api.getArray("/children", true).map(::Profile)
                val faces = people.await()
                val dogs = animals.await()
                if (scope != model.api.scope) return@coroutineScope
                val rows = buildList {
                    faces?.objects("items")?.forEach { row ->
                        val media = row.optJSONObject("media") ?: return@forEach
                        add(PendingSubject(Memory(media), row, false))
                    }
                    dogs?.objects("items")?.forEach { group ->
                        val media = Memory(group.getJSONObject("media"))
                        group.objects("dogs").forEach { dog -> add(PendingSubject(media, dog, true)) }
                    }
                }.filter { it.pending }.sortedByDescending { it.media.id }
                val f = faces?.optionalInt("next_cursor")
                val p = dogs?.optionalInt("next_cursor")
                profiles = family
                subjects = rows
                faceCount = faces?.getInt("pending_faces") ?: faceCount
                petCount = dogs?.getInt("pending_pets") ?: petCount
                next = if (p == null && f == null) null else ReviewCursor(f, p, f == null, p == null)
                history = when (move) {
                    1 -> history + before
                    -1 -> history.dropLast(1)
                    2 -> emptyList()
                    else -> history
                }
                before = target
            }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { error = failure.message ?: "读取待确认照片失败，请重试。" }
        finally { loading = false }
    }

    suspend fun confirm(model: AppModel, chosen: List<PendingSubject>, profile: Profile) {
        if (submitting || loading || model.api.account.value?.admin != true) return
        submitting = true
        val scope = model.api.scope
        error = ""
        notice = ""
        try {
            val (path, payload) = pendingRequest(chosen, profile, subjects)
            val result = model.change(path, "PUT", payload)
            if (scope != model.api.scope) return
            val reviewed = chosen.mapTo(mutableSetOf()) { it.key }
            subjects = subjects.filterNot { it.key in reviewed }
            unchecked = unchecked - reviewed
            skipped = skipped - reviewed
            notice = "已确认 ${result.getInt("confirmed")} 项，加入${profile.label}相册。"
            val batch = review
            val tail = batch?.items?.drop(batch.index + 1).orEmpty().filter { it.key !in reviewed && it.key !in skipped }
            review = if (batch?.continuous == true && tail.isNotEmpty()) batch.copy(items = tail, index = 0, feedback = notice) else null
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { error = failure.message ?: "保存失败，选择已保留。" }
        finally { submitting = false }
    }

    private fun used(): Set<Int> = (archive.asSequence().filter { it.kind == "event" && it.title.startsWith(SmartStory.PREFIX) } +
        saved.asSequence()).flatMap { it.raw.ids("media_ids") }.toSet()

    private fun filterSaved(plans: List<SmartStory>): List<SmartStory> {
        val covered = used()
        return plans.filter { plan -> plan.shots.none { it.id in covered } }
    }

    suspend fun loadStories(model: AppModel, more: Boolean = false) {
        if (loadingStories || model.api.account.value?.admin != true || more && moreStories == null) return
        val scope = model.api.scope
        loadingStories = true
        storyError = ""
        try {
            val rows = (if (more) archive else emptyList()).toMutableList()
            val seen = rows.mapTo(mutableSetOf()) { it.key }
            var cursor = if (more) moreStories else null
            val firstDay = rows.lastOrNull()?.day
            var pages = 0
            do {
                val path = YearlyApi.query("/timeline", buildList {
                    add("group_folders" to "false"); add("page_size" to "100")
                    cursor?.let { add("cursor" to it) }
                })
                val page = model.api.getObject(path, true)
                if (scope != model.api.scope) return
                rows += page.objects("items").map(::Memory).filter { seen.add(it.key) }
                pages++
                cursor = page.text("next_cursor").ifBlank { null }
            } while (cursor != null && pages < 3 && rows.lastOrNull()?.day == (firstDay ?: rows.firstOrNull()?.day))
            val scores: Map<Int, Int> = if (more) clarity else try {
                val groups = model.api.getObject("/curation/groups?scope=all&limit=24", true)
                buildMap {
                    for (item in groups.objects("items").flatMap { it.objects("items") }) {
                        val quality = item.optJSONObject("quality") ?: continue
                        val frame = quality.objects("frames").firstOrNull { it.getInt("frame") == quality.getInt("representative") }
                        if (frame != null) put(item.getJSONObject("media").getInt("id"), frame.getInt("clarity"))
                    }
                }
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { emptyMap() }
            val partial = if (cursor == null) null else rows.lastOrNull()?.day
            val plans = withContext(Dispatchers.Default) { SmartStory.stories(rows.filter { it.day != partial }, scores) }
            if (scope != model.api.scope) return
            archive = rows
            clarity = scores
            moreStories = cursor
            stories = filterSaved(plans)
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { storyError = failure.message ?: "读取相册失败，请重试。" }
        finally { loadingStories = false }
    }

    suspend fun loadHistory(model: AppModel, more: Boolean = false) {
        if (loadingHistory || model.api.account.value?.admin != true) return
        val page = if (more) historyPage ?: return else 1
        loadingHistory = true
        historyError = ""
        val scope = model.api.scope
        try {
            val events = model.api.getObject("/events?page_size=100&page=$page", true)
            if (scope != model.api.scope) return
            val entries = events.objects("items").filter { it.text("title").startsWith(SmartStory.PREFIX) }.map(::Memory)
            saved = ((if (more) saved else listOfNotNull(justSaved)) + entries).distinctBy { it.id }
            if (!more) justSaved = null
            historyPage = if (page * 100 < events.getInt("total")) page + 1 else null
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { historyError = failure.message ?: "读取精选失败，请重试。" }
        finally { loadingHistory = false }
    }

    suspend fun save(model: AppModel, edit: HighlightDraft, sharing: Boolean) {
        if (edit.saving || model.api.account.value?.admin != true) return
        val scope = model.api.scope
        edit.saving = true
        edit.error = ""
        try {
            val request = edit.story.event(edit.selected, edit.name, sharing)
            val day = edit.story.day
            val path = YearlyApi.query("/timeline", listOf("start" to "${day}T00:00:00", "end" to "${day}T23:59:59.999999",
                "q" to SmartStory.PREFIX, "page_size" to "100"))
            val page = model.api.getObject(path, true)
            if (scope != model.api.scope) return
            val found = page.objects("items").firstOrNull { it.text("kind") == "event" &&
                it.text("title").startsWith(SmartStory.PREFIX) && it.ids("media_ids") == edit.selected }
            val event = Memory(found ?: model.change("/events", "POST", request))
            if (scope != model.api.scope) return
            justSaved = event
            saved = listOf(event) + saved.filterNot { it.id == event.id }
            stories = filterSaved(stories)
            draft = null
            showStories = false
            records = true
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: Exception) { edit.error = failure.message ?: "保存失败，选择已保留。" }
        finally { edit.saving = false }
    }
}
