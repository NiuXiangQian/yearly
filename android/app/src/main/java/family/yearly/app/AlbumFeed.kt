package family.yearly.app

import androidx.compose.runtime.*
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

internal enum class AlbumLoad { INITIAL, OLDER, NEWER }

internal fun Destination.albumParameters(familyID: Int?, cursor: String?, before: Boolean): List<Pair<String, String>> {
    val filter = when (page) {
        "recent" -> TimelineFilter(byUpload = true)
        "archive" -> TimelineFilter(anchorMedia = requireNotNull(item).id)
        "profile-album" -> TimelineFilter(people = ids, anchor = day)
        "favorites" -> TimelineFilter()
        else -> error("无法识别相册")
    }
    return buildList {
        addAll(filter.parameters())
        add("include_day_ages" to "true")
        if (page == "favorites") add("favorites_only" to "true")
        if (familyID != null && familyID in filter.people) {
            add("contains_me" to "true")
            add("expected_family_profile_id" to familyID.toString())
        }
        cursor?.let { add("cursor" to it) }
        if (before) add("before" to "true")
    }
}

/** Route-local pages. Pushing an album must never replace the main timeline query or scroll position. */
internal class AlbumFeed {
    var unreadOnly by mutableStateOf(false)
        private set
    var rows by mutableStateOf(emptyList<Memory>())
        private set
    var next by mutableStateOf<String?>(null)
        private set
    var previous by mutableStateOf<String?>(null)
        private set
    var batchCaption by mutableStateOf<String?>(null)
        private set
    var loadedThrough by mutableIntStateOf(0)
        private set
    var splitDayAges by mutableStateOf<Map<String, List<DayAge>>>(emptyMap())
        private set
    var loading by mutableStateOf(false)
        private set
    var failure by mutableStateOf("")
        private set
    var retry = AlbumLoad.INITIAL
        private set
    var revision = -1
        private set
    private var serial = 0
    var newestRequest by mutableIntStateOf(0)
        private set

    fun showNewest() {
        filterUnread(false)
        newestRequest++
    }

    fun filterUnread(only: Boolean) {
        if (unreadOnly == only) return
        serial++
        unreadOnly = only
        loading = false
        failure = ""
        rows = emptyList()
        splitDayAges = emptyMap()
        previous = null
        next = null
        revision = -1
    }

    /** Keep the preview sequence stable while viewed items become read, including prefetched pages. */
    fun preparePreview(visible: List<Memory>) {
        if (unreadOnly) rows = visible
    }

    fun markRead(notices: Collection<Int>) {
        val ids = notices.toSet()
        rows = rows.map { row ->
            if (row.raw.optionalInt("notice_id") in ids) Memory(JSONObject(row.raw.toString()).put("unread", false))
            else row
        }
    }

    suspend fun load(model: AppModel, destination: Destination, direction: AlbumLoad = AlbumLoad.INITIAL) {
        val initial = direction == AlbumLoad.INITIAL
        val before = direction == AlbumLoad.NEWER
        val cursor = when (direction) {
            AlbumLoad.INITIAL -> null
            AlbumLoad.NEWER -> previous ?: return
            AlbumLoad.OLDER -> next ?: return
        }
        if (loading) return
        val ticket = ++serial
        val scope = model.api.scope
        val version = model.inboxVersion
        val mediaRevision = model.revision
        loading = true
        failure = ""
        retry = direction
        try {
            val response = when (destination.page) {
                "inbox" -> model.api.getObject("/family/updates?unread_only=$unreadOnly" +
                    (if (destination.resource.isNotBlank()) "&batch_id=${destination.resource}" else "") +
                    (cursor?.let { "&before=$it" } ?: ""), true)
                "selection" -> {
                    val start = cursor?.toInt() ?: 0
                    val chunk = destination.ids.drop(start).take(100)
                    model.api.write("/family/selection", "POST", json("ids" to chunk), invalidateLists = false)
                        .apply { if (start + chunk.size < destination.ids.size) put("next_cursor", start + chunk.size) }
                }
                else -> {
                    val parameters = destination.albumParameters(model.api.account.value?.familyProfileId, cursor, before)
                    model.api.getObject(YearlyApi.query("/timeline", parameters), true)
                }
            }
            if (scope != model.api.scope || ticket != serial) return
            if (destination.page == "inbox") {
                batchCaption = response.optJSONObject("batch")?.let { FamilyAlerts.batchAlert(it)?.caption }
                if (initial) loadedThrough = response.getInt("latest_id")
                if (model.inboxVersion == version) model.receivedSummary(scope, response)
            }
            val page = response.objects("items").map(::Memory)
            val ages = response.splitDayAges()
            splitDayAges = if (initial) ages else splitDayAges + ages
            rows = when (direction) {
                AlbumLoad.INITIAL -> page
                AlbumLoad.OLDER -> rows + page
                AlbumLoad.NEWER -> page + rows
            }.distinctBy { it.key }
            if (!before) next = response.text("next_cursor").ifEmpty { null }
            if (initial || before) previous = response.text("previous_cursor").ifEmpty { null }
            revision = mediaRevision
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (ticket == serial && scope == model.api.scope) failure = error.message ?: "加载失败"
        } finally {
            if (ticket == serial) loading = false
        }
    }
}
