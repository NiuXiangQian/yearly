package family.yearly.app

import android.content.Context
import android.net.Uri
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.AtomicFile
import java.io.File
import java.io.RandomAccessFile
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import okhttp3.RequestBody
import okio.BufferedSink
import org.json.JSONArray
import org.json.JSONObject

internal enum class UploadSelectionSource { DOCUMENT, DEVICE_ALBUM, SHARE }

/** Manifest contains source descriptions and server task IDs, with no session or signed URLs. */
data class UploadResource(
    val path: String,
    val name: String,
    val mime: String,
    val role: String,
    val size: Long,
    val sha: String,
    val crc: String,
    val task: JSONObject? = null,
    val uploaded: Long = 0,
    val complete: Boolean = false,
) {
    fun specification() =
        json(
            "original_filename" to name,
            "mime_type" to mime,
            "file_role" to role,
            "file_size" to size,
            "sha256" to sha,
            "crc64" to crc,
        )

    fun serialize() =
        specification()
            .put("path", path)
            .put("task", task ?: JSONObject.NULL)
            .put("uploaded", uploaded)
            .put("complete", complete)

    companion object {
        fun parse(value: JSONObject) =
            UploadResource(
                value.getString("path"),
                value.getString("original_filename"),
                value.getString("mime_type"),
                value.getString("file_role"),
                value.getLong("file_size"),
                value.getString("sha256"),
                value.getString("crc64"),
                value.optJSONObject("task"),
                value.optLong("uploaded"),
                value.optBoolean("complete"),
            )
    }
}

data class UploadNotificationBatch(val id: String, val size: Int) {
    fun jsonValue() = json("id" to id, "size" to size)

    // Partial batches only settle when even the last retry or pause has ended.
    fun completedCount(entries: List<UploadItem>): Int? =
        if (entries.any { !it.terminal }) null else entries.count { it.phase == "complete" }
}

/** The result stays available after the server has acknowledged the upload notification. */
data class UploadConfirmation(val id: String, val order: Long)

private val UploadItem.resultId get() = confirmation?.id ?: id

internal data class UploadResult(
    val id: String, val number: Int?, val successful: Set<Int>, val failed: List<String>,
    val completed: Int, val adminsOnly: Int, val skipped: Int, val cancelled: Int,
) {
    companion object {
        fun settled(items: List<UploadItem>, admin: Boolean): List<UploadResult> {
            val active = items.filter { it.inUploadBatch && it.confirmed && !it.historyCleared }.map { it.resultId }.toSet()
            val groups = items.filter { it.confirmed && !it.historyCleared && it.resultId in active }
                .groupBy { it.resultId }
                .entries.sortedBy { it.value.first().confirmation?.order ?: 0 }
            return groups.mapIndexedNotNull { index, (id, group) ->
                if (group.any { !it.terminal && it.phase != "failed" }) return@mapIndexedNotNull null
                val completed = group.filter { it.phase == "complete" }
                val visible = completed.filter { admin || it.fields.optBoolean("share_allowed", true) }
                UploadResult(
                    id, (index + 1).takeIf { groups.size > 1 }, visible.mapNotNull { it.mediaId }.toSet(),
                    group.filter { it.phase == "failed" }.map { it.id },
                    completed.size, completed.count { !it.fields.optBoolean("share_allowed", true) },
                    group.count { it.phase == "skipped" }, group.count { it.phase == "cancelled" },
                )
            }.asReversed()
        }
    }
}

data class UploadItem(
    val id: String,
    val site: String,
    val owner: Int,
    val source: String,
    val name: String,
    val mime: String,
    val phase: String = "selected",
    val message: String = "",
    val resources: List<UploadResource> = emptyList(),
    val fields: JSONObject = JSONObject(),
    val children: Set<Int> = emptySet(),
    val batch: String = "",
    val archive: String = "",
    val confirmed: Boolean = false,
    val mediaId: Int? = null,
    val contentId: String? = null,
    val preparedBytes: Long = 0,
    val speed: Long = 0,
    val speedUpdatedAt: Long = 0,
    val requestStarted: Boolean = false,
    val notificationBatch: UploadNotificationBatch? = null,
    val historyCleared: Boolean = false,
    val confirmation: UploadConfirmation? = null,
    val inUploadBatch: Boolean = false,
) {
    val preparing get() = phase == "selected" || phase == "preparing"
    val transferring get() = confirmed && (preparing || phase in listOf("ready", "queued", "uploading", "waiting"))

    val terminal
        get() = phase in listOf("complete", "cancelled", "skipped")

    val size
        get() = resources.sumOf { it.size }

    val uploaded
        get() = resources.sumOf { if (it.complete) it.size else it.uploaded }

    val type
        get() =
            if (resources.size == 2) "live_photo"
            else if (mime.startsWith("video/")) "video" else "photo"

    val label
        get() =
            when (phase) {
                "selected" -> "等待提取"
                "preparing" -> "准备原片"
                "ready" -> "待确认上传"
                "queued" -> "等待上传"
                "uploading" -> "上传中"
                "waiting" -> "等待网络恢复"
                "paused" -> "已暂停"
                "failed" -> "失败，可重试"
                "complete" -> "已完成"
                "cancelled" -> "已取消"
                "skipped" -> "重复已跳过"
                else -> phase
            }

    fun serialize() =
        json(
            "id" to id,
            "site" to site,
            "owner" to owner,
            "source" to source,
            "name" to name,
            "mime" to mime,
            "phase" to phase,
            "message" to message,
            "resources" to JSONArray(resources.map { it.serialize() }),
            "fields" to fields,
            "children" to children,
            "batch" to batch,
            "archive" to archive,
            "confirmed" to confirmed,
            "mediaId" to mediaId,
            "contentId" to contentId,
            "requestStarted" to requestStarted,
            "notificationBatch" to notificationBatch?.jsonValue(),
            "historyCleared" to historyCleared,
            "confirmation" to confirmation?.let { json("id" to it.id, "order" to it.order) },
            "inUploadBatch" to inUploadBatch,
        )

    companion object {
        fun parse(row: JSONObject): UploadItem {
            val phase = row.text("phase")
            val notification = row.optJSONObject("notificationBatch")?.let {
                UploadNotificationBatch(it.getString("id"), it.getInt("size"))
            }
            return UploadItem(
                row.getString("id"),
                row.getString("site"),
                row.getInt("owner"),
                row.text("source"),
                row.getString("name"),
                row.getString("mime"),
                if (phase in listOf("selected", "preparing", "queued", "uploading", "waiting")) "paused"
                else phase,
                row.text("message"),
                row.objects("resources").map(UploadResource::parse),
                row.optJSONObject("fields") ?: JSONObject(),
                row.ids("children"),
                row.text("batch"),
                row.text("archive"),
                row.optBoolean("confirmed"),
                row.optionalInt("mediaId"),
                row.text("contentId").ifBlank { null },
                requestStarted = row.optBoolean("requestStarted", row.optBoolean("confirmed")),
                notificationBatch = notification,
                confirmation = row.optJSONObject("confirmation")?.let {
                    UploadConfirmation(it.getString("id"), it.getLong("order"))
                } ?: notification?.let { UploadConfirmation(it.id, 0) },
                inUploadBatch = row.optBoolean("inUploadBatch", row.optBoolean("confirmed") &&
                    (notification != null || phase !in listOf("complete", "cancelled", "skipped"))),
                historyCleared = row.optBoolean("historyCleared"),
            )
        }
    }
}

class UploadQueue(
    private val context: Context,
    private val api: YearlyApi,
    private val scope: CoroutineScope,
    private val startTransferService: () -> Unit = {},
) {
    private val directory = File(context.noBackupFilesDir, "original-queue").apply { mkdirs() }
    private val manifest = AtomicFile(File(directory, "queue.json"))
    private val mutableItems = MutableStateFlow<List<UploadItem>>(emptyList())
    val items = mutableItems.asStateFlow()
    private val jobs = mutableMapOf<String, Job>()
    private var uploadWorker: Pair<String, Job>? = null
    private val retryJobs = mutableMapOf<String, Job>()
    private val closingBatches = mutableSetOf<String>()
    private val retryAttempts = mutableMapOf<String, Int>()
    private val activeCalls = java.util.concurrent.ConcurrentHashMap<String, okhttp3.Call>()
    private val preferences =
        context.getSharedPreferences("upload-preferences", Context.MODE_PRIVATE)
    var loadError: String = ""
        private set

    init {
        if (manifest.baseFile.exists()) {
            try {
                mutableItems.value =
                    JSONArray(String(manifest.readFully())).objects().map(UploadItem::parse)
            } catch (error: Exception) {
                loadError = "上传记录读取失败，已保留本机原件。${error.message.orEmpty()}"
            }
        }
    }

    fun visible(): List<UploadItem> =
        items.value.filter { it.site == api.currentSite && it.owner == api.account.value?.id }

    fun rememberedChildren(): Set<Int> =
        preferences
            .getString(api.scope, "")
            .orEmpty()
            .split(',')
            .mapNotNull(String::toIntOrNull)
            .toSet()

    fun rememberChildren(ids: Set<Int>) {
        preferences.edit().putString(api.scope, ids.joinToString(",")).apply()
    }

    private fun save() {
        check(loadError.isBlank()) { loadError }
        val output = manifest.startWrite()
        try {
            output.write(JSONArray(items.value.map { it.serialize() }).toString().toByteArray())
            manifest.finishWrite(output)
        } catch (error: Exception) {
            manifest.failWrite(output)
            throw error
        }
    }

    private fun update(id: String, persist: Boolean = true, change: (UploadItem) -> UploadItem) {
        mutableItems.value = items.value.map { if (it.id == id) change(it) else it }
        if (persist) save()
    }

    private fun item(id: String) = items.value.first { it.id == id }

    private fun folder(id: String) = File(directory, id).apply { mkdirs() }

    private fun local(id: String, resource: UploadResource): File {
        require(
            resource.path == File(resource.path).name && resource.path !in listOf("", ".", "..")
        )
        return File(File(directory, id), resource.path)
    }

    internal fun cachedOriginal(entry: UploadItem, role: String = "original"): File? =
        entry.resources.firstOrNull { it.role == role }
            ?.let { resource -> runCatching { local(entry.id, resource) }.getOrNull() }

    internal fun select(uris: List<Uri>, source: UploadSelectionSource = UploadSelectionSource.DOCUMENT) {
        check(loadError.isBlank()) { loadError }
        val owner = requireNotNull(api.account.value).id
        val additions =
            uris.distinct().mapNotNull { uri ->
                val type = context.contentResolver.getType(uri)
                if (source == UploadSelectionSource.SHARE &&
                    type?.let { it.startsWith("image/") || it.startsWith("video/") } != true
                ) return@mapNotNull null
                // MediaStore album URIs stay readable through the runtime storage permission.
                if (source != UploadSelectionSource.DEVICE_ALBUM) {
                    try {
                        context.contentResolver.takePersistableUriPermission(uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } catch (denied: SecurityException) {
                        if (source != UploadSelectionSource.SHARE) throw denied
                        // Shared URIs can have a temporary read grant only.
                    }
                }
                val name =
                    context.contentResolver
                        .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                        ?.use { if (it.moveToFirst()) it.getString(0) else null }
                        ?: "original-${UUID.randomUUID()}"
                val safeName = name.replace(Regex("[/\\\\\\x00-\\x1f]"), "_").take(255)
                UploadItem(
                    UUID.randomUUID().toString(),
                    api.currentSite,
                    owner,
                    uri.toString(),
                    safeName,
                    type ?: mimeFor(safeName),
                )
            }
        require(additions.isNotEmpty()) { "未收到可读取的照片或视频。" }
        mutableItems.value +=
            additions.filter { added ->
                visible().none { !it.terminal && it.source == added.source }
            }
        save()
        prepareNext()
    }

    private fun prepareNext() {
        val current = visible()
        val pending = current.any { it.preparing }
        for (prepared in current.filter { it.confirmed && it.phase == "ready" }) {
            if (!pending || prepared.contentId == null || prepared.resources.size > 1) {
                update(prepared.id) {
                    it.copy(phase = "queued", archive = it.archive.ifBlank {
                        OriginalMetadata.archiveFallback(it.fields)?.first?.substringBefore('T').orEmpty()
                    })
                }
            }
        }
        startNext()
        if (current.none { it.phase == "preparing" }) current.firstOrNull { it.phase == "selected" }?.let { prepare(it.id) }
    }

    private fun prepare(id: String) {
        if (jobs[id]?.isActive == true) return
        jobs[id] =
            scope.launch {
                update(id) { it.copy(phase = "preparing", message = "", preparedBytes = 0) }
                try {
                    val selected = item(id)
                    val result =
                        withContext(Dispatchers.IO) {
                            val root = folder(id)
                            root.listFiles()?.forEach { it.delete() }
                            val existingBytes =
                                directory.walkTopDown().filter(File::isFile).sumOf(File::length)
                            val target = File(root, "original")
                            val options = android.os.Bundle()
                            if (android.os.Build.VERSION.SDK_INT >= 31)
                                options.putBoolean(
                                    android.provider.MediaStore.EXTRA_ACCEPT_ORIGINAL_MEDIA_FORMAT,
                                    true,
                                )
                            context.contentResolver
                                .openTypedAssetFileDescriptor(
                                    Uri.parse(selected.source),
                                    "*/*",
                                    options,
                                )!!
                                .use { descriptor ->
                                    descriptor.createInputStream().use { source ->
                                        target.outputStream().use { output ->
                                            val buffer = ByteArray(1024 * 1024)
                                            var copied = 0L
                                            while (true) {
                                                currentCoroutineContext().ensureActive()
                                                val count = source.read(buffer)
                                                if (count < 0) break
                                                if (
                                                    directory.usableSpace < 512L * 1024 * 1024 ||
                                                        existingBytes + copied + count >
                                                            8L * 1024 * 1024 * 1024
                                                ) {
                                                    error("原片缓存达到 8 GiB 或剩余空间不足 512 MiB，请先完成已有任务。")
                                                }
                                                output.write(buffer, 0, count)
                                                copied += count
                                                withContext(Dispatchers.Main) {
                                                    update(id, false) {
                                                        it.copy(preparedBytes = copied)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            val coroutine = currentCoroutineContext()
                            fun resource(
                                file: File,
                                name: String,
                                mime: String,
                                role: String,
                            ): UploadResource {
                                val fingerprint =
                                    file.inputStream().use {
                                        FileIntegrity.fingerprint(it) { coroutine.ensureActive() }
                                    }
                                return UploadResource(
                                    file.name,
                                    name,
                                    mime,
                                    role,
                                    fingerprint.size,
                                    fingerprint.sha256,
                                    fingerprint.crc64,
                                )
                            }
                            val original =
                                resource(target, selected.name, selected.mime, "original")
                            val metadata =
                                OriginalMetadata.read(target, selected.mime.startsWith("video/"))
                            metadata.fields
                                .getJSONObject("metadata")
                                .put(
                                    "android_source_dates",
                                    OriginalMetadata.sourceDates(
                                        context,
                                        Uri.parse(selected.source),
                                    ),
                                )
                            val resources = mutableListOf(original)
                            if (
                                !selected.mime.startsWith("video/") &&
                                    OriginalMetadata.extractMotionPhoto(
                                        target,
                                        File(root, "motion"),
                                    )
                            ) {
                                resources +=
                                    resource(
                                        File(root, "motion"),
                                        selected.name.substringBeforeLast('.') + ".mp4",
                                        "video/mp4",
                                        "live_video",
                                    )
                            }
                            Triple(resources.toList(), metadata.fields, metadata.contentId)
                        }
                    update(id) {
                        it.copy(
                            resources = result.first,
                            fields = JSONObject(result.second.toString()).apply {
                                if (it.confirmed) listOf("share_allowed", "link_share_allowed").forEach { flag ->
                                    if (it.fields.has(flag)) put(flag, it.fields.getBoolean(flag))
                                }
                            },
                            contentId = result.third,
                            phase = "ready",
                            preparedBytes = 0,
                        )
                    }
                    try {
                        context.contentResolver.releasePersistableUriPermission(
                            Uri.parse(selected.source), android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    } catch (_: SecurityException) {
                        // Temporary share grants expire with the activity.
                    }
                    pairOriginals()
                    if (items.value.none { it.id == id }) return@launch
                    val prepared = item(id)
                    val duplicate =
                        visible().firstOrNull { other ->
                            other.id != id &&
                                other.phase != "cancelled" &&
                                other.resources.isNotEmpty() &&
                                other.resources.map { it.sha to it.role }.toSet() ==
                                    prepared.resources.map { it.sha to it.role }.toSet()
                        }
                    if (duplicate != null) {
                        update(id) {
                            it.copy(
                                phase = "skipped",
                                message = "与队列中的 ${duplicate.name} 相同，已跳过重复原件。",
                                mediaId = duplicate.mediaId.takeIf { duplicate.phase == "complete" || duplicate.phase == "skipped" },
                            )
                        }
                        folder(id).deleteRecursively()
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    update(id) {
                        it.copy(phase = "failed", message = error.message ?: "原片读取失败，请重新选择。")
                    }
                } finally {
                    jobs.remove(id)
                    prepareNext()
                }
            }
    }

    private fun pairOriginals() {
        val ready =
            visible().filter {
                it.phase == "ready" && it.contentId != null && it.resources.size == 1
            }
        for (photo in ready.filter { !it.mime.startsWith("video/") }) {
            val video =
                ready.firstOrNull {
                    it.mime.startsWith("video/") && it.contentId == photo.contentId && it.confirmed == photo.confirmed &&
                        it.notificationBatch == photo.notificationBatch &&
                        (!it.confirmed || it.batch == photo.batch && it.children == photo.children && it.archive == photo.archive &&
                            it.fields.optBoolean("share_allowed", true) == photo.fields.optBoolean("share_allowed", true) &&
                            it.fields.optBoolean("link_share_allowed", true) == photo.fields.optBoolean("link_share_allowed", true))
                } ?: continue
            val videoResource = video.resources.single()
            val destination = File(folder(photo.id), "motion")
            check(local(video.id, videoResource).renameTo(destination)) { "配对原件整理失败" }
            update(photo.id) {
                it.copy(
                    resources =
                        it.resources + videoResource.copy(path = "motion", role = "live_video")
                )
            }
            mutableItems.value = items.value.filter { it.id != video.id }
            folder(video.id).deleteRecursively()
            save()
        }
    }

    fun confirm(
        ids: Set<String>, children: Set<Int>, batch: String, archive: String,
        allowSharing: Boolean = true, adminsOnly: Boolean = false, includePreparing: Boolean = false,
    ) {
        check(api.account.value?.canWrite == true) { "此账户没有上传权限" }
        if (archive.isNotBlank()) java.time.LocalDate.parse(archive)
        val candidates = visible().filter { it.id in ids && !it.confirmed && (it.phase == "ready" || includePreparing && it.preparing) }
        if (candidates.isEmpty()) return
        startTransferService()
        rememberChildren(children)
        val group = UploadNotificationBatch(UUID.randomUUID().toString(), candidates.count { !it.requestStarted })
        val current = visible()
        val receipt = UploadConfirmation(group.id, (current.maxOfOrNull { it.confirmation?.order ?: 0L } ?: 0L) + 1)
        val confirmed = candidates.map { it.id }.toSet()
        val retire = if (current.any { it.inUploadBatch && !it.terminal && it.phase != "failed" }) emptySet()
            else current.filter { it.inUploadBatch }.map { it.id }.toSet()
        mutableItems.value = items.value.map {
            when (it.id) {
                in retire -> it.copy(inUploadBatch = false)
                !in confirmed -> it
                else -> {
                    val configured = if (it.requestStarted) it else it.copy(
                        children = children, batch = batch, notificationBatch = group,
                        archive = archive.ifBlank { OriginalMetadata.archiveFallback(it.fields)?.first?.substringBefore('T').orEmpty() },
                        fields = JSONObject(it.fields.toString()).apply {
                            remove("share_allowed")
                            remove("link_share_allowed")
                            if (!allowSharing || adminsOnly) {
                                put("share_allowed", !adminsOnly)
                                put("link_share_allowed", allowSharing)
                            }
                        },
                    )
                    configured.copy(confirmed = true, message = "", confirmation = receipt, inUploadBatch = true)
                }
            }
        }
        save()
        prepareNext()
    }

    private fun acknowledgeBatch(batch: UploadNotificationBatch) {
        mutableItems.value = items.value.mapNotNull {
            when {
                it.notificationBatch != batch -> it
                it.historyCleared -> null
                else -> it.copy(notificationBatch = null)
            }
        }
        save()
    }

    internal fun finishSettledBatches() {
        if (api.account.value?.canWrite != true) return
        val account = api.scope
        val groups = visible().filter { it.notificationBatch != null }.groupBy { requireNotNull(it.notificationBatch) }
        for ((batch, rows) in groups) {
            if (batch.id in closingBatches || rows.any { it.id == uploadWorker?.first }) continue
            val completed = batch.completedCount(rows) ?: continue
            if (completed == 0 || completed == batch.size) {
                acknowledgeBatch(batch)
                continue
            }
            closingBatches.add(batch.id)
            scope.launch {
                try {
                    for (attempt in 0..3) {
                        if (api.account.value?.canWrite != true || api.scope != account) break
                        try {
                            api.write("/family/upload-batches/${batch.id}/finish", "POST",
                                json("completed" to completed), invalidateLists = false)
                            acknowledgeBatch(batch)
                            break
                        } catch (cancel: CancellationException) {
                            throw cancel
                        } catch (_: Exception) {
                            if (attempt == 3) break // Revisit the persisted group when the app resumes.
                            delay(2_000L shl attempt)
                        }
                    }
                } finally {
                    closingBatches.remove(batch.id)
                }
            }
        }
    }

    private fun startNext() {
        finishSettledBatches()
        if (uploadWorker != null) return
        visible().firstOrNull { it.phase == "queued" }?.let { upload(it.id) }
    }

    fun pause(id: String) {
        cancelTransfer(id)
        update(id) { it.copy(phase = "paused", message = "任务保留在本机，可继续。", speed = 0) }
    }

    fun pauseAll() {
        items.value.filter { it.transferring || it.phase in listOf("selected", "preparing") }
            .forEach { pause(it.id) }
    }

    private fun cancelTransfer(id: String) {
        jobs[id]?.cancel()
        uploadWorker?.takeIf { it.first == id }?.second?.cancel()
        retryJobs.remove(id)?.cancel()
        retryAttempts.remove(id)
        activeCalls.remove(id)?.cancel()
    }

    private fun waitForNetwork(id: String, error: Exception) {
        val attempt = (retryAttempts[id] ?: 0) + 1
        retryAttempts[id] = attempt
        val wait = (15_000L shl (attempt - 1).coerceIn(0, 4)).coerceAtMost(120_000L)
        update(id) { it.copy(phase = "waiting", message = error.message ?: "网络暂时不可用，将自动重试。", speed = 0) }
        retryJobs[id] = scope.launch {
            delay(wait)
            retryJobs.remove(id)
            if (visible().any { it.id == id && it.phase == "waiting" }) {
                update(id) { it.copy(phase = "queued", message = "") }
                startNext()
            }
        }
    }

    fun restoreSelection(ids: Set<String>) {
        for (entry in visible().filter { it.id in ids && it.confirmed && !it.terminal }) {
            cancelTransfer(entry.id)
            update(entry.id) { it.copy(confirmed = false, phase = if (it.resources.isEmpty()) "paused" else "ready",
                notificationBatch = if (it.requestStarted) it.notificationBatch else null,
                confirmation = null, inUploadBatch = false, message = "", speed = 0) }
        }
        startNext()
    }

    fun resume(id: String) {
        val current = item(id)
        check(current.site == api.currentSite && current.owner == api.account.value?.id) {
            "请使用创建任务的账户登录"
        }
        if (current.confirmed && !current.inUploadBatch) {
            val active = visible().filter { it.inUploadBatch }
            val retire = if (active.any { !it.terminal && it.phase != "failed" }) emptySet()
                else active.map { it.id }.toSet()
            mutableItems.value = items.value.map {
                when (it.id) {
                    id -> it.copy(inUploadBatch = true)
                    in retire -> it.copy(inUploadBatch = false)
                    else -> it
                }
            }
        }
        if (current.resources.isEmpty()) {
            if (current.confirmed) startTransferService()
            update(id) { it.copy(phase = "selected", message = "") }
            prepareNext()
        } else if (!current.confirmed) update(id) { it.copy(phase = "ready", message = "") }
        else {
            startTransferService()
            retryJobs.remove(id)?.cancel()
            retryAttempts.remove(id)
            update(id) {
                it.copy(phase = "queued", message = "", archive = if (it.requestStarted) it.archive else it.archive.ifBlank {
                    OriginalMetadata.archiveFallback(it.fields)?.first?.substringBefore('T').orEmpty()
                })
            }
            startNext()
        }
    }

    fun cancel(id: String) {
        cancelTransfer(id)
        update(id) { it.copy(phase = "cancelled", message = "已取消，释放本机原件缓存。", speed = 0) }
        folder(id).deleteRecursively()
        prepareNext()
    }

    fun clearFinished() {
        val removed = visible().filter { it.terminal }.map { it.id }.toSet()
        // Retain pending counts across a restart, even when local history has been cleared.
        mutableItems.value = items.value.mapNotNull {
            when {
                it.id !in removed -> it
                it.notificationBatch != null -> it.copy(historyCleared = true)
                else -> null
            }
        }
        removed.forEach { folder(it).deleteRecursively() }
        save()
    }

    private fun upload(id: String) {
        val worker =
            scope.launch(start = CoroutineStart.LAZY) {
                update(id) { it.copy(phase = "uploading", message = "", speed = 0) }
                try {
                    val current = item(id)
                    val actor = Account.parse(api.getObject("/auth/me", true))
                    check(actor.id == current.owner && actor.canWrite) { "请使用创建任务的账户继续上传" }
                    if (current.resources.any { it.task == null }) {
                        if (!current.requestStarted) update(id) { it.copy(requestStarted = true) }
                        val body =
                            JSONObject(current.fields.toString()).apply {
                                put("media_type", current.type)
                                put(
                                    "files",
                                    JSONArray(current.resources.map { it.specification() }),
                                )
                                put("child_ids", JSONArray(current.children.toList()))
                                put("batch_name", current.batch)
                                current.notificationBatch?.let { put("upload_batch", it.jsonValue()) }
                                put(
                                    "timeline_date",
                                    current.archive.ifBlank { null } ?: JSONObject.NULL,
                                )
                            }
                        val created = retryUpload {
                            api.write("/uploads", "POST", body, current.id)
                        }
                        if (created.optBoolean("duplicate") && created.objects("tasks").isEmpty()) {
                            update(id) {
                                it.copy(
                                    phase = "skipped",
                                    mediaId = created.getInt("media_id"),
                                    message = "站点已有相同原件，已合并关联。",
                                )
                            }
                            folder(id).deleteRecursively()
                            return@launch
                        }
                        val tasks = created.objects("tasks")
                        check(tasks.size == current.resources.size) { "服务端返回的资源数量不匹配" }
                        val resources =
                            current.resources.map { resource ->
                                val task = tasks.single { it.text("file_role") == resource.role }
                                check(
                                    task.getLong("file_size") == resource.size &&
                                        task.getString("sha256") == resource.sha &&
                                        task.getInt("part_size") in 0..(128 * 1024 * 1024)
                                ) {
                                    "上传任务与原件不匹配"
                                }
                                resource.copy(task = task)
                            }
                        update(id) {
                            it.copy(resources = resources, mediaId = created.getInt("media_id"))
                        }
                    }
                    for (resourceIndex in item(id).resources.indices) uploadResource(
                        id,
                        resourceIndex,
                    )
                    update(id) {
                        it.copy(phase = "complete", message = "所有原件均通过服务端完整性校验。", speed = 0)
                    }
                    folder(id).deleteRecursively()
                    api.invalidate()
                    retryAttempts.remove(id)
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    currentCoroutineContext().ensureActive()
                    if (error.isTransferFailure()) waitForNetwork(id, error)
                    else {
                        retryAttempts.remove(id)
                        update(id) {
                            it.copy(phase = "failed", message = error.message ?: "上传失败，可重试。", speed = 0)
                        }
                    }
                }
            }
        // Reserve the worker before dispatch so bulk resume cannot start the same queued file twice.
        uploadWorker = id to worker
        worker.invokeOnCompletion {
            scope.launch(Dispatchers.Main) {
                uploadWorker = null
                startNext()
            }
        }
        worker.start()
    }

    private suspend fun uploadResource(id: String, index: Int) {
        val resource = item(id).resources[index]
        if (resource.complete) return
        val task = requireNotNull(resource.task)
        val taskId = task.getString("id")
        val status = retryUpload { api.getObject("/uploads/$taskId", true) }
        fun checkpoint(bytes: Long, complete: Boolean, persist: Boolean = true, speed: Long = 0) {
            update(id, persist) { entry ->
                entry.copy(
                    resources =
                        entry.resources.mapIndexed { position, old ->
                            if (
                                index == position &&
                                    (persist || (entry.phase == "uploading" && !old.complete))
                            )
                                old.copy(
                                    uploaded = if (persist) bytes else maxOf(old.uploaded, bytes),
                                    complete = complete,
                                )
                            else old
                        },
                    speed = speed,
                    speedUpdatedAt = if (speed > 0) SystemClock.elapsedRealtime() else 0,
                )
            }
        }
        if (status.text("status") == "complete") {
            checkpoint(resource.size, true)
            return
        }
        check(status.text("status") in listOf("pending", "uploading")) { "任务已失效，请取消后重新选择原件。" }
        val file = local(id, resource)
        withContext(Dispatchers.IO) {
            FileIntegrity.verify(file, resource.size, resource.sha, resource.crc)
        }
        val partSize = task.getInt("part_size").toLong()
        val direct = partSize == 0L
        val span = if (direct) resource.size else partSize
        val count = ((resource.size + span - 1) / span).toInt()
        check(count in 1..10000) { "分片数量超出上传协议限制" }
        val parts = status.objects("parts")
        val numbers = parts.map { it.getInt("number") }.toSet()
        check(
            numbers.size == parts.size &&
                parts.all { part ->
                    val number = part.getInt("number")
                    number in 1..count &&
                        part.getLong("size") ==
                            minOf(span, resource.size - (number - 1) * span)
                }
        ) {
            "服务端分片记录不匹配"
        }
        val objectUploaded = direct && status.getBoolean("uploaded")
        var completed = if (objectUploaded) resource.size else parts.sumOf { it.getLong("size") }
        checkpoint(completed, false)
        for (number in 1..count) {
            if (objectUploaded || number in numbers) continue
            currentCoroutineContext().ensureActive()
            val length = minOf(span, resource.size - (number - 1) * span)
            retryUpload {
                val signed = api.write("/uploads/$taskId/sign?number=$number", "POST")
                val completedBefore = completed
                val started = System.nanoTime()
                withContext(Dispatchers.IO) {
                    val coroutine = currentCoroutineContext()
                    val requestBody =
                        object : RequestBody() {
                            // The request carries the exact Content-Type from the COS signature.
                            override fun contentType(): okhttp3.MediaType? = null

                            override fun contentLength() = length

                            override fun writeTo(sink: BufferedSink) {
                                RandomAccessFile(file, "r").use { source ->
                                    source.seek((number - 1) * span)
                                    val buffer = ByteArray(256 * 1024)
                                    var sent = 0L
                                    var lastReport = 0L
                                    while (sent < length) {
                                        coroutine.ensureActive()
                                        val read =
                                            source.read(
                                                buffer,
                                                0,
                                                minOf(buffer.size.toLong(), length - sent).toInt(),
                                            )
                                        check(read > 0) { "本机原件缓存不完整" }
                                        sink.write(buffer, 0, read)
                                        sent += read
                                        val now = System.nanoTime()
                                        if (now - lastReport > 250_000_000) {
                                            val bytes = sent
                                            val elapsed = now - started
                                            val speed = if (elapsed >= 750_000_000L) {
                                                (sent * 1_000_000_000.0 / elapsed).toLong()
                                            } else 0L
                                            scope.launch {
                                                coroutine.ensureActive()
                                                checkpoint(
                                                    completedBefore + bytes,
                                                    false,
                                                    false,
                                                    speed,
                                                )
                                            }
                                            lastReport = now
                                        }
                                    }
                                }
                            }
                        }
                    val url = signed.getString("url").toHttpUrl()
                    check(url.isHttps) { "上传地址必须使用 HTTPS" }
                    val request = Request.Builder().url(url).put(requestBody)
                    val headers = signed.getJSONObject("headers")
                    for (name in listOf("Content-Type", "x-cos-meta-sha256", "x-cos-forbid-overwrite")) {
                        if (headers.has(name)) request.header(name, headers.getString(name))
                    }
                    val call = api.client.newCall(request.build())
                    activeCalls[id] = call
                    try {
                        call.execute().use { response ->
                            // A lost response can lead to an overwrite conflict. Complete still checks the object.
                            if (!response.isSuccessful && !(direct && response.code == 409)) {
                                val code =
                                    Regex("<Code>([A-Za-z0-9]+)</Code>")
                                        .find(response.peekBody(4096).string())
                                        ?.groupValues
                                        ?.get(1)
                                throw ApiFailure(
                                    response.code,
                                    "原件上传失败（${response.code}${code?.let { "/$it" }.orEmpty()}），可重试。",
                                    objectStore = true,
                                )
                            }
                        }
                    } finally {
                        activeCalls.remove(id, call)
                    }
                }
            }
            completed += length
            checkpoint(completed, false)
        }
        val completion = retryUpload { api.write("/uploads/$taskId/complete", "POST") }
        check(completion.text("status") == "complete") { "服务端尚未确认原件完整性，请重试。" }
        checkpoint(resource.size, true)
    }

    companion object {
        fun mimeFor(name: String): String =
            when (name.substringAfterLast('.').lowercase()) {
                "mov" -> "video/quicktime"
                "mp4",
                "m4v" -> "video/mp4"
                "heic",
                "heif" -> "image/heic"
                "png" -> "image/png"
                "webp" -> "image/webp"
                else -> "image/jpeg"
            }
    }
}

suspend fun <T> retryUpload(operation: suspend () -> T): T {
    repeat(3) { attempt ->
        try {
            return operation()
        } catch (failure: CancellationException) {
            throw failure
        } catch (failure: Exception) {
            if (!failure.isTransferFailure() || attempt == 2) throw failure
            delay(1000L shl attempt)
        }
    }
    error("上传重试未完成")
}


private fun Exception.isTransferFailure(): Boolean =
    this is java.io.IOException || this is ApiFailure &&
        (status >= 500 || status == 429 || (objectStore && status in listOf(403, 409)))
