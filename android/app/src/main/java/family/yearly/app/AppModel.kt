package family.yearly.app

import android.app.Application
import android.content.Intent
import android.net.Uri
import androidx.core.content.ContextCompat
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

class YearlyApplication : Application() {
    val api by lazy { YearlyApi(this) }
    private val uploadScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val uploads by lazy {
        UploadQueue(this, api, uploadScope) {
            ContextCompat.startForegroundService(this, Intent(this, UploadService::class.java))
        }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    companion object {
        lateinit var instance: YearlyApplication
            private set
    }
}

enum class MediaRestriction(val parameter: String, val label: String) {
    SHARING_BLOCKED("sharing_blocked", "禁止外链分享"),
    ADMIN_ONLY("admin_only", "仅管理员可见"),
}

data class TimelineFilter(
    val batch: String = "",
    val year: Int? = null,
    val type: String = "",
    val restriction: MediaRestriction? = null,
    val people: Set<Int> = emptySet(),
    val matchAll: Boolean = false,
    val uploader: Int? = null,
    val start: String = "",
    val end: String = "",
    val ascending: Boolean = false,
    val byUpload: Boolean = false,
    val anchor: String = "",
    val anchorMedia: Int? = null,
    val trash: Boolean = false,
) : java.io.Serializable {
    val anchored get() = anchor.isNotEmpty() || anchorMedia != null
    val filterCount get() = listOf(
        year != null, batch.isNotBlank(), people.isNotEmpty(), uploader != null,
        type.isNotBlank(), restriction != null, start.isNotBlank() || end.isNotBlank(),
    ).count { it }

    fun cleared() = TimelineFilter(ascending = ascending, byUpload = byUpload, trash = trash)

    internal fun isDateJumpFrom(loaded: TimelineFilter?): Boolean =
        loaded != null && anchorMedia == null && anchor.isNotEmpty() && loaded.anchor != anchor &&
            copy(anchor = loaded.anchor) == loaded

    private val firstDay get() = listOfNotNull(start.ifBlank { null }, year?.let { "$it-01-01" }).maxOrNull()
    private val lastDay get() = listOfNotNull(end.ifBlank { null }, year?.let { "$it-12-31" }).minOrNull()
    val emptyRange get() = firstDay?.let { first -> lastDay?.let { first > it } } == true

    internal fun shareInput(hasSelection: Boolean = false) = TimelineShareInput(
        profiles = people.toSet(),
        start = firstDay?.takeUnless { byUpload },
        end = lastDay?.takeUnless { byUpload },
        omitted = buildList {
            if (matchAll && people.size > 1) add("人物需同时出现")
            if (type.isNotEmpty()) add("媒体类型")
            if (restriction != null) add("权限范围")
            if (uploader != null) add("上传人")
            if (batch.isNotBlank()) add("上传批次")
            if (byUpload) add("上传日期")
            if (hasSelection) add("仅限已勾选的影像")
        },
    )

    fun dateParameters(upload: Boolean = byUpload): List<Pair<String, String>> = buildList {
        fun boundary(value: String, following: Boolean): String {
            val day = LocalDate.parse(value).plusDays(if (following) 1 else 0)
            return if (upload)
                day.atStartOfDay(ZoneId.systemDefault()).toInstant().toString().removeSuffix("Z")
            else "${day}T00:00:00"
        }
        firstDay?.let { add("start" to boundary(it, false)) }
        lastDay?.let { add("end" to boundary(it, true)) }
    }

    fun parameters(): MutableList<Pair<String, String>> {
        val values =
            mutableListOf(
                "group_folders" to "false",
                "page_size" to "40",
                "order" to if (ascending) "asc" else "desc",
                "media_positions" to "true",
                "status" to if (trash) "deleted" else "active",
            )
        if (batch.isNotBlank()) values += "batch_name" to batch
        if (type.isNotBlank()) values += "media_type" to type
        restriction?.let { values += "restriction" to it.parameter }
        uploader?.let { values += "owner_id" to it.toString() }
        people.sorted().forEach { values += "child_id" to it.toString() }
        if (matchAll && people.size > 1) values += "match" to "all"
        values += dateParameters()
        if (byUpload) {
            values += "date_basis" to "upload"
            values +=
                "timezone_offset_minutes" to
                    (java.time.OffsetDateTime.now().offset.totalSeconds / 60).toString()
        }
        if (anchor.isNotBlank()) values += "anchor_day" to anchor
        anchorMedia?.let { values += "anchor_media_id" to it.toString() }
        return values
    }
}

internal enum class TimelinePageEdge { START, END }

class AppModel(application: Application) : AndroidViewModel(application) {
    private val yearlyApplication = application as YearlyApplication
    val api = yearlyApplication.api
    val uploads = yearlyApplication.uploads
    var restoring by mutableStateOf(true)
    private var operations by mutableIntStateOf(0)
    val busy: Boolean
        get() = operations > 0

    var error by mutableStateOf("")
    var tab by mutableStateOf(AlbumTab.ALBUM)
    var pendingUploadBatch by mutableStateOf<String?>(null)
    var unread by mutableIntStateOf(0)
        private set
    var latestNotice by mutableIntStateOf(0)
        private set
    private val noticeWrites = Mutex()
    var inboxVersion = 0
        private set

    fun receivedSummary(scope: String, value: JSONObject): List<UploadBatchAlert> {
        if (api.scope != scope || api.account.value == null) return emptyList()
        inboxVersion++
        unread = value.getInt("unread")
        latestNotice = value.getInt("latest_id")
        return FamilyAlerts.observe(yearlyApplication, scope, value, false)
    }

    var sharedMedia by mutableStateOf<List<Uri>>(emptyList())
    var memories by mutableStateOf<List<Memory>>(emptyList())
    var profiles by mutableStateOf<List<Profile>>(emptyList())
    var uploaders by mutableStateOf<List<JSONObject>>(emptyList())
    var total by mutableStateOf(0)
    var dates by mutableStateOf<List<String>>(emptyList())
    var availableYears by mutableStateOf<List<Int>?>(null)
        private set
    var splitDayAges by mutableStateOf<Map<String, List<DayAge>>>(emptyMap())
        private set
    var sharing by mutableStateOf<Map<String, Boolean>>(emptyMap())
    var filter by mutableStateOf(TimelineFilter())
        private set

    var loading by mutableStateOf(false)
    internal var loadingPage by mutableStateOf<TimelinePageEdge?>(null)
        private set
    internal var pageErrors by mutableStateOf<Map<TimelinePageEdge, String>>(emptyMap())
        private set
    var nextCursor by mutableStateOf<String?>(null)
    var previousCursor by mutableStateOf<String?>(null)
    var hasNewer by mutableStateOf(false)
    var revision by mutableStateOf(0)
    private var loadJob: Job? = null
    private var loadGeneration = 0
    private var loadedFilter by mutableStateOf<TimelineFilter?>(null)
    internal val hasLoadedTimeline get() = loadedFilter == filter
    internal val dateJumpOrigin get() = loadedFilter?.takeIf { filter.isDateJumpFrom(it) }
    internal var dateJumpError by mutableStateOf<String?>(null)
        private set
    private var olderPages = 0
    private var newerPages = 0

    init {
        viewModelScope.launch {
            try {
                if (api.account.value == null && api.savedSite.isNotBlank()) {
                    api.configure(api.savedSite)
                    api.restore()
                }
                if (api.account.value != null) reload()
            } catch (failure: Exception) {
                error = failure.message ?: "无法恢复登录状态"
            } finally {
                restoring = false
            }
        }
        viewModelScope.launch {
            var previous: Int? = null
            api.account.collect { account ->
                if (account == null && previous != null) {
                    if (api.sessionMessage.isNotBlank()) error = api.sessionMessage
                    uploads.pauseAll()
                    FamilyAlerts.clear(yearlyApplication)
                    unread = 0
                    latestNotice = 0
                    pendingUploadBatch = null
                    inboxVersion++
                    memories = emptyList()
                    profiles = emptyList()
                    uploaders = emptyList()
                    total = 0
                    dates = emptyList()
                    availableYears = null
                    yearRequest++
                    sharing = emptyMap()
                    splitDayAges = emptyMap()
                    nextCursor = null
                    previousCursor = null
                    hasNewer = false
                    pageErrors = emptyMap()
                    loadJob?.cancel()
                    loadedFilter = null
                    filter = TimelineFilter()
                }
                previous = account?.id
            }
        }
    }

    fun run(action: suspend () -> Unit) {
        operations++
        error = ""
        viewModelScope.launch {
            try {
                action()
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                error = failure.message ?: "操作失败，请重试。"
            } finally {
                operations--
            }
        }
    }

    suspend fun reload() {
        val accountScope = api.scope
        val profiles = api.getArray("/children").map(::Profile)
        val uploaders = api.getArray("/uploaders")
        if (accountScope != api.scope) return
        this.profiles = profiles
        this.uploaders = uploaders
        load(preserveWindow = true)
    }

    internal fun cancelDateJump() {
        val original = dateJumpOrigin ?: return
        loadGeneration++
        loadJob?.cancel()
        filter = original
        loading = false
        loadingPage = null
        dateJumpError = null
    }

    fun applyFilter(value: TimelineFilter) {
        if (filter.byUpload != value.byUpload) {
            availableYears = null
            yearRequest++
        }
        filter = value
        load()
    }

    fun refresh(beforeItemsChanged: ((List<Memory>) -> Unit)? = null) {
        api.invalidate()
        load(beforeItemsChanged = beforeItemsChanged)
        val session = api.scope
        viewModelScope.launch {
            try {
                val refreshedProfiles = api.getArray("/children").map(::Profile)
                val refreshedUploaders = api.getArray("/uploaders")
                if (session == api.scope) {
                    profiles = refreshedProfiles
                    uploaders = refreshedUploaders
                    loadYears(refresh = true)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // The timeline reload reports its own failures. Keep the existing filter options.
            }
        }
    }

    private var yearRequest = 0
    suspend fun loadYears(refresh: Boolean = false) {
        if (!refresh && availableYears != null) return
        val ticket = ++yearRequest
        val accountScope = api.scope
        val byUpload = filter.byUpload
        val params = TimelineFilter(byUpload = byUpload).parameters().filter {
            it.first !in setOf("page_size", "media_positions")
        } + ("years_only" to "true")
        val page = api.getObject(YearlyApi.query("/timeline", params), refresh)
        if (ticket == yearRequest && accountScope == api.scope && byUpload == filter.byUpload) {
            availableYears = page.ids("years").sortedDescending()
        }
    }

    fun load(
        more: Boolean = false,
        newer: Boolean = false,
        preserveWindow: Boolean = !more,
        showPageErrorInBanner: Boolean = true,
        beforeItemsChanged: ((List<Memory>) -> Unit)? = null,
    ) {
        if (more && (loading || loadedFilter != filter)) return
        if (more && !(if (newer) hasNewer else nextCursor != null)) return
        if (!more) loadJob?.cancel()
        val ticket = ++loadGeneration
        val requested = filter
        val accountScope = api.scope
        if (api.account.value == null) return
        val preserve = preserveWindow && requested == loadedFilter
        val edge = if (more) {
            if (newer) TimelinePageEdge.START else TimelinePageEdge.END
        } else null
        loadJob = viewModelScope.launch {
            loading = true
            loadingPage = edge
            if (edge == null) dateJumpError = null
            pageErrors = if (edge == null) emptyMap() else pageErrors - edge
            if (edge == null || showPageErrorInBanner) error = ""
            try {
                val params = requested.parameters()
                suspend fun fetch(cursor: String?, before: Boolean, includeDates: Boolean): TimelinePage {
                    if (requested.emptyRange) return TimelinePage(emptyList(), 0, null, null, emptyList(), emptyMap(), emptyMap())
                    val query = buildList {
                        addAll(params)
                        add("include_day_ages" to "true")
                        api.account.value?.familyProfileId?.let { me ->
                            if (!requested.trash && me in requested.people && (requested.people.size == 1 || requested.matchAll)) {
                                add("contains_me" to "true")
                                add("expected_family_profile_id" to me.toString())
                            }
                        }
                        cursor?.let { add("cursor" to it) }
                        if (before) add("before" to "true")
                        if (includeDates) add("include_dates" to "true")
                    }
                    return TimelinePage.parse(api.getObject(YearlyApi.query("/timeline", query)))
                }
                if (more) {
                    val page = fetch(if (newer) previousCursor else nextCursor, newer, false)
                    if (ticket != loadGeneration || accountScope != api.scope) return@launch
                    val updated = (if (newer) page.items + memories else memories + page.items).distinctBy { it.key }
                    beforeItemsChanged?.invoke(updated)
                    memories = updated
                    total = page.total
                    sharing += page.sharing
                    splitDayAges += page.splitDayAges
                    if (newer) {
                        previousCursor = page.previous
                        hasNewer = page.previous != null
                        newerPages++
                    } else {
                        nextCursor = page.next
                        olderPages++
                    }
                    return@launch
                }

                val first = fetch(null, false, true)
                var older = first
                var newerCursor: String? = null
                val loaded = first.items.toMutableList()
                val rules = first.sharing.toMutableMap()
                val ages = first.splitDayAges.toMutableMap()
                val previousOlderCount = if (preserve) olderPages else 0
                val previousNewerCount = if (preserve) newerPages else 0
                var restoredOlder = 0
                var restoredNewer = 0
                repeat(previousOlderCount) {
                    val cursor = older.next ?: return@repeat
                    older = fetch(cursor, false, false)
                    loaded += older.items
                    rules += older.sharing
                    ages += older.splitDayAges
                    restoredOlder++
                }
                if (first.items.isNotEmpty()) repeat(previousNewerCount) {
                    if (it > 0 && newerCursor == null) return@repeat
                    val recent = fetch(newerCursor, true, false)
                    loaded.addAll(0, recent.items)
                    rules += recent.sharing
                    ages += recent.splitDayAges
                    newerCursor = recent.previous
                    restoredNewer++
                }
                if (ticket != loadGeneration || accountScope != api.scope) return@launch
                val updated = loaded.distinctBy { it.key }
                beforeItemsChanged?.invoke(updated)
                memories = updated
                total = first.total
                dates = first.dates
                sharing = rules
                splitDayAges = ages
                nextCursor = older.next
                previousCursor = newerCursor
                hasNewer = if (restoredNewer > 0) newerCursor != null else requested.anchored && first.items.isNotEmpty()
                olderPages = restoredOlder
                newerPages = restoredNewer
                loadedFilter = requested
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                if (ticket == loadGeneration && accountScope == api.scope) {
                    val message = failure.message ?: "时间线加载失败"
                    if (edge != null) pageErrors = pageErrors + (edge to message)
                    if (dateJumpOrigin != null) dateJumpError = message
                    else if (edge == null || showPageErrorInBanner) error = message
                }
            } finally {
                if (ticket == loadGeneration) {
                    loadingPage = null
                    loading = false
                }
            }
        }
    }

    fun markNoticesRead(ids: List<Int>, done: () -> Unit = {}) {
        if (ids.isEmpty()) return
        val scope = api.scope
        run {
            noticeWrites.withLock {
                for (chunk in ids.distinct().chunked(200)) {
                    if (scope != api.scope) return@withLock
                    val data = api.write("/family/updates/read", "POST", json("ids" to chunk), invalidateLists = false)
                    receivedSummary(scope, data)
                }
                if (scope == api.scope) done()
            }
        }
    }

    fun recordMediaVisit(id: Int) {
        viewModelScope.launch {
            try {
                api.recordMediaVisit(id)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // A failed count request should not interrupt the preview.
            }
        }
    }

    suspend fun change(path: String, method: String, body: JSONObject = JSONObject()): JSONObject {
        val result = api.write(path, method, body)
        revision++
        load()
        return result
    }
}
