package family.yearly.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private enum class UploadStage(val title: String) {
    Selection("待上传"),
    Transfers("任务"),
    History("已结束"),
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun UploadScreen(
    model: AppModel,
    requestedDay: String,
    consumeDay: () -> Unit,
    showRecent: () -> Unit,
    showSelection: (Set<Int>) -> Unit,
    locateMedia: (Int) -> Unit,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    val canWrite = account?.canWrite == true
    fun archiveAction(entry: UploadItem): (() -> Unit)? {
        val id = entry.mediaId ?: return null
        if (entry.phase != "complete" && entry.phase != "skipped") return null
        if (account?.admin != true && !entry.fields.optBoolean("share_allowed", true)) return null
        return { locateMedia(id) }
    }
    val queue = model.uploads
    val allItems by queue.items.collectAsStateWithLifecycle()
    val items = allItems.filter { it.site == model.api.currentSite && it.owner == account?.id }
    val selections = items.filter { !it.terminal && !it.confirmed }
    val transfers = items.filter { !it.terminal && it.confirmed }
    val history = items.filter { it.terminal }.asReversed()
    val readyItems = selections.filter { it.phase == "ready" }
    var excludedReady by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    val ready = readyItems.filterNot { it.id in excludedReady }
    val preparing = selections.filter { it.preparing }
    val active = transfers.filter { it.transferring }.sortedBy { it.phase != "uploading" }
    var stageChoice by rememberSaveable { mutableStateOf<UploadStage?>(null) }
    val stage =
        stageChoice ?: if (transfers.isEmpty()) UploadStage.Selection else UploadStage.Transfers
    var batch by rememberSaveable { mutableStateOf("") }
    var archive by rememberSaveable { mutableStateOf("") }
    var people by rememberSaveable { mutableStateOf(queue.rememberedChildren()) }
    var allowSharing by rememberSaveable { mutableStateOf(true) }
    var adminsOnly by rememberSaveable { mutableStateOf(false) }
    var uploadWhilePreparing by rememberSaveable { mutableStateOf(false) }
    val pendingSelection = if (uploadWhilePreparing) preparing.filterNot { it.id in excludedReady } else emptyList()
    val candidates = ready + pendingSelection
    var settings by rememberSaveable { mutableStateOf(false) }
    var choosingBatch by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var expandedPhase by rememberSaveable(stage) { mutableStateOf("") }
    var expandedTask by rememberSaveable(stage) { mutableStateOf<String?>(null) }
    var previewId by rememberSaveable(model.api.scope, account?.id) { mutableStateOf<String?>(null) }
    var previewIds by rememberSaveable(model.api.scope, account?.id) { mutableStateOf(emptyList<String>()) }
    var cancelling by remember { mutableStateOf<UploadItem?>(null) }
    var confirmingWarning by remember { mutableStateOf(false) }
    var confirmingPeople by remember { mutableStateOf(false) }
    val uploadPreferences = model.getApplication<YearlyApplication>().getSharedPreferences("upload-preferences", 0)
    val notificationRequest = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    var clearHistory by remember { mutableStateOf(false) }
    var uploadGroup by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
    LaunchedEffect(transfers.isNotEmpty(), uploadGroup.isEmpty()) {
        if (uploadGroup.isEmpty() && transfers.isNotEmpty()) uploadGroup = transfers.map { it.id }.toSet()
    }
    val batchName = batch.trim()
    val batchError =
        if (batchName.codePointCount(0, batchName.length) > 255) "批次名称最多 255 个字符" else ""
    val listState = rememberLazyListState()
    LaunchedEffect(stage) { listState.scrollToItem(0) }
    LaunchedEffect(requestedDay) {
        if (requestedDay.isNotBlank()) {
            archive = requestedDay
            stageChoice = UploadStage.Selection
            consumeDay()
        }
    }
    fun startUpload() {
        val ids = candidates.map { it.id }.toSet()
        if (ids.isEmpty() || batchError.isNotEmpty()) return
        model.run {
            queue.confirm(ids, people, batchName, archive, allowSharing, adminsOnly, includePreparing = uploadWhilePreparing)
            uploadGroup = if (transfers.isEmpty()) ids else uploadGroup + ids
            stageChoice = UploadStage.Transfers
            if (android.os.Build.VERSION.SDK_INT >= 33 && !uploadPreferences.getBoolean("asked_for_notifications", false)) {
                uploadPreferences.edit().putBoolean("asked_for_notifications", true).apply()
                notificationRequest.launch(android.Manifest.permission.POST_NOTIFICATIONS)
            }
            batch = ""
            archive = ""
            allowSharing = true
            adminsOnly = false
            uploadWhilePreparing = false
        }
    }
    fun addPicked(uris: List<Uri>, source: UploadSelectionSource = UploadSelectionSource.DOCUMENT) {
        if (uris.isNotEmpty()) {
            stageChoice = UploadStage.Selection
            model.run { queue.select(uris, source) }
        }
    }
    val filesPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { addPicked(it) }
    val photoContract = remember { ActivityResultContracts.PickMultipleVisualMedia(AlbumSelectionLimit) }
    val photoPicker = rememberLauncherForActivityResult(photoContract) { addPicked(it) }
    val context = LocalContext.current
    var showDeviceAlbum by rememberSaveable(model.api.scope) { mutableStateOf(false) }
    val albumPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) showDeviceAlbum = true
        else model.error = "请允许 Yearly 访问相册，或从文件导入。"
    }
    val albumReadPermission = Manifest.permission.READ_EXTERNAL_STORAGE
    val pickPhotos: () -> Unit = {
        val request = PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
        if (photoContract.createIntent(context, request).action != Intent.ACTION_OPEN_DOCUMENT) {
            photoPicker.launch(request)
        } else if (ContextCompat.checkSelfPermission(context, albumReadPermission) == PackageManager.PERMISSION_GRANTED) {
            showDeviceAlbum = true
        } else {
            albumPermission.launch(albumReadPermission)
        }
    }
    if (canWrite && showDeviceAlbum) {
        DeviceAlbumPicker(onDismiss = { showDeviceAlbum = false }) { selected ->
            showDeviceAlbum = false
            addPicked(selected, UploadSelectionSource.DEVICE_ALBUM)
        }
    }
    val pickFiles = { filesPicker.launch(arrayOf("image/*", "video/*")) }
    val tasks = if (stage == UploadStage.Selection) selections else transfers
    val toggleTask: (String) -> Unit = { id -> expandedTask = if (expandedTask == id) null else id }
    val interruptions = tasks.filter { it.phase == expandedPhase }
    val visibleTasks = when (stage) {
        UploadStage.Selection -> interruptions + preparing + readyItems
        UploadStage.Transfers -> active + interruptions
        UploadStage.History -> history
    }
    fun openPreview(entry: UploadItem) {
        previewIds = visibleTasks.map { it.id }
        previewId = entry.id
    }
    previewId?.let { id ->
        val byId = items.associateBy(UploadItem::id)
        val pages = previewIds.mapNotNull(byId::get)
        if (pages.any { it.id == id }) UploadTaskPreview(model.api, queue, pages, id) { previewId = null }
    }
    Column(Modifier.fillMaxSize()) {
        AlbumHeading(
            "上传",
            actions = {
                if (canWrite) {
                    if (stage == UploadStage.Selection && selections.isNotEmpty()) {
                        IconButton(pickPhotos) { Icon(Icons.Outlined.AddPhotoAlternate, "添加照片与视频") }
                    }
                    Box {
                        IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "任务操作") }
                        DropdownMenu(menu, { menu = false }) {
                            when (stage) {
                                UploadStage.Selection -> {
                                    DropdownMenuItem(
                                        { Text("从文件导入") },
                                        {
                                            menu = false
                                            pickFiles()
                                        },
                                    )
                                    DropdownMenuItem(
                                        { Text("批次设置") },
                                        {
                                            menu = false
                                            settings = true
                                        },
                                    )
                                    if (preparing.isNotEmpty())
                                        DropdownMenuItem(
                                            { Text("暂停准备") },
                                            {
                                                menu = false
                                                preparing.forEach { queue.pause(it.id) }
                                            },
                                        )
                                }
                                UploadStage.Transfers -> {
                                    if (transfers.isNotEmpty())
                                        DropdownMenuItem(
                                            { Text("退回 ${transfers.size} 项到待上传") },
                                            {
                                                menu = false
                                                queue.restoreSelection(
                                                    transfers.map { it.id }.toSet()
                                                )
                                                stageChoice = UploadStage.Selection
                                            },
                                        )
                                    DropdownMenuItem(
                                        { Text("查看最近上传") },
                                        {
                                            menu = false
                                            showRecent()
                                        },
                                    )
                                }
                                UploadStage.History -> {
                                    DropdownMenuItem(
                                        { Text("查看最近上传") },
                                        {
                                            menu = false
                                            showRecent()
                                        },
                                    )
                                    if (history.isNotEmpty())
                                        DropdownMenuItem(
                                            { Text("清除已结束记录") },
                                            {
                                                menu = false
                                                clearHistory = true
                                            },
                                        )
                                }
                            }
                        }
                    }
                }
            },
        )
        if (!canWrite) {
            EmptyState("此账号为只读账号", "上传需要家庭编辑权限。")
            return
        }
        val counts = listOf(selections.size, transfers.size, history.size)
        if (LocalDensity.current.fontScale >= 1.5f) {
            Box(Modifier.padding(horizontal = 16.dp)) {
                Choice(
                    "任务状态",
                    stage.name,
                    UploadStage.entries.map { it.name to "${it.title} ${counts[it.ordinal]} 项" },
                ) {
                    stageChoice = UploadStage.valueOf(it)
                }
            }
        } else {
            Surface(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                shape = MaterialTheme.shapes.medium,
            ) {
                Row(
                    Modifier.selectableGroup().padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    UploadStage.entries.forEach { option ->
                        val selected = stage == option
                        Surface(
                            Modifier.weight(1f),
                            color =
                                if (selected) MaterialTheme.colorScheme.primaryContainer
                                else MaterialTheme.colorScheme.surface,
                            shape = MaterialTheme.shapes.small,
                        ) {
                            Column(
                                Modifier.selectable(selected, role = Role.Tab) {
                                        stageChoice = option
                                    }
                                    .heightIn(min = 48.dp)
                                    .padding(horizontal = 4.dp, vertical = 5.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.Center,
                            ) {
                                val tint =
                                    if (selected) MaterialTheme.colorScheme.onPrimaryContainer
                                    else MaterialTheme.colorScheme.onSurfaceVariant
                                Text(
                                    option.title,
                                    color = tint,
                                    style = MaterialTheme.typography.labelLarge,
                                    textAlign = TextAlign.Center,
                                    maxLines = 1,
                                )
                                Text(
                                    counts[option.ordinal].toString(),
                                    color = tint,
                                    style = MaterialTheme.typography.labelSmall,
                                )
                            }
                        }
                    }
                }
            }
        }
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (queue.loadError.isNotBlank()) item { ErrorBanner(queue.loadError) }
            if (stage == UploadStage.Selection && selections.isEmpty()) {
                item {
                    Column(
                        Modifier.fillMaxWidth().padding(top = 44.dp, start = 12.dp, end = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Surface(Modifier.size(78.dp), shape = CircleShape, color = MaterialTheme.colorScheme.primaryContainer) {
                            Icon(Icons.Outlined.AddPhotoAlternate, null, Modifier.padding(19.dp), tint = MaterialTheme.colorScheme.primary)
                        }
                        Text("添加到家庭相册", style = MaterialTheme.typography.titleLarge)
                        Text("选好照片后，再确认家人、日期和可见范围。", color = MaterialTheme.colorScheme.onSurfaceVariant,
                            style = MaterialTheme.typography.bodyMedium)
                        Button(pickPhotos, Modifier.heightIn(min = 48.dp), shape = MaterialTheme.shapes.small) {
                            Icon(Icons.Outlined.Add, null)
                            Spacer(Modifier.width(8.dp))
                            Text("选择照片与视频")
                        }
                        TextButton(pickFiles) { Text("从文件导入") }
                    }
                }
            }
            if (stage == UploadStage.Selection && preparing.isNotEmpty())
                item {
                    val bytes = preparing.sumOf { it.preparedBytes }
                    val reading = preparing.count { it.phase == "preparing" }
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            "准备原片 ${preparing.size} 项",
                            style = MaterialTheme.typography.titleMedium,
                        )
                        if (reading > 0) {
                            LinearProgressIndicator(Modifier.fillMaxWidth())
                            Text(
                                "已读取 ${byteLabel(bytes)}",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                    }
                }
            if (stage == UploadStage.Transfers) {
                val batchItems = items.filter { it.id in uploadGroup && it.confirmed && it.phase != "cancelled" }
                if (active.isNotEmpty() || batchItems.any { it.phase == "paused" }) item {
                    UploadProgressCard(active, batchItems.ifEmpty { transfers }, canWrite) {
                        active.forEach { queue.pause(it.id) }
                    }
                }
                items(active, key = { it.id }) {
                    UploadRow(it, queue, { cancelling = it }, archiveAction(it), expandedTask == it.id, { toggleTask(it.id) },
                        { openPreview(it) })
                }
            }
            if (stage != UploadStage.History) {
                val operation = if (stage == UploadStage.Selection) "准备" else "上传"
                for (phase in listOf("failed", "paused")) {
                    val interrupted = tasks.filter { it.phase == phase }
                    if (interrupted.isEmpty()) continue
                    item("section-$phase") {
                        val expanded = expandedPhase == phase
                        val status = if (phase == "failed") "失败" else "已暂停"
                        val action = if (phase == "failed") "重试" else "继续"
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            TextButton({ expandedPhase = if (expanded) "" else phase }) {
                                Text("$status ${interrupted.size} 项")
                                Icon(
                                    if (expanded) Icons.Outlined.ExpandLess
                                    else Icons.Outlined.ExpandMore,
                                    null,
                                )
                            }
                            FilledTonalButton({
                                model.run { interrupted.forEach { queue.resume(it.id) } }
                            }) {
                                Text("$action$operation")
                            }
                        }
                    }
                    if (expandedPhase == phase)
                        items(interrupted, key = { it.id }) { entry ->
                            UploadRow(
                                entry,
                                queue,
                                requestCancel = { cancelling = entry },
                                showUploaded = archiveAction(entry),
                                expanded = expandedTask == entry.id,
                                toggle = { toggleTask(entry.id) },
                                preview = { openPreview(entry) },
                            )
                        }
                }
            }
            if (stage == UploadStage.Selection) {
                items(preparing, key = { it.id }) { entry ->
                    UploadRow(entry, queue, { cancelling = entry }, archiveAction(entry), expandedTask == entry.id,
                        { toggleTask(entry.id) }, { openPreview(entry) }, entry.id !in excludedReady,
                        include = if (uploadWhilePreparing) ({ included ->
                            excludedReady = if (included) excludedReady - entry.id else excludedReady + entry.id
                        }) else null,
                    )
                }
                if (readyItems.isNotEmpty()) item("ready") {
                    Text("已就绪 ${readyItems.size} 项", style = MaterialTheme.typography.titleMedium)
                }
                items(readyItems, key = { it.id }) { entry ->
                    UploadRow(entry, queue, { cancelling = entry }, archiveAction(entry), expandedTask == entry.id,
                        { toggleTask(entry.id) }, { openPreview(entry) }, entry.id !in excludedReady) { included ->
                        excludedReady = if (included) excludedReady - entry.id else excludedReady + entry.id
                    }
                }
            }
            if (stage == UploadStage.Transfers) {
                val existingGroup = uploadGroup.intersect(items.map { it.id }.toSet())
                val finished = history.filter { it.id in existingGroup }
                if (finished.isNotEmpty() && finished.size == existingGroup.size) {
                    item {
                        val completed = finished.count { it.phase == "complete" }
                        Surface(shape = MaterialTheme.shapes.medium) {
                            Column(
                                Modifier.fillMaxWidth().padding(16.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text(
                                    if (completed > 0) "上传完成" else "本批已结束",
                                    style = MaterialTheme.typography.titleMedium,
                                )
                                val countsByPhase = listOf(
                                    completed to "成功",
                                    finished.count { it.phase == "skipped" } to "重复",
                                    finished.count { it.phase == "cancelled" } to "取消",
                                )
                                Text(countsByPhase.filter { it.first > 0 }.joinToString(" · ") { (count, label) -> "$label $count" })
                                val successes = finished.filter { it.phase == "complete" }.mapNotNull { it.mediaId }.toSet()
                                if (successes.isNotEmpty()) Button({ showSelection(successes) }) {
                                    Text("查看本次上传 · ${successes.size} 项")
                                }
                                Button(pickPhotos) { Text("继续上传") }
                                TextButton({ stageChoice = UploadStage.History }) {
                                    Text("查看记录")
                                }
                            }
                        }
                    }
                } else if (transfers.isEmpty()) item {
                    EmptyState("暂无上传任务")
                    TextButton({ stageChoice = UploadStage.Selection }) { Text("前往待上传") }
                }
            }
            if (stage == UploadStage.History) {
                if (history.isEmpty()) item { EmptyState("暂无记录") }
                items(history, key = { it.id }) {
                    UploadRow(it, queue, { cancelling = it }, archiveAction(it), expandedTask == it.id, { toggleTask(it.id) },
                        { openPreview(it) })
                }
                if (history.any { it.phase == "complete" }) item { TextButton(showRecent) { Text("查看最近上传") } }
            }
        }
        if (stage == UploadStage.Selection && (selections.isNotEmpty() || archive.isNotBlank())) {
            Surface {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                    if (archive.isNotBlank())
                        Text("归档到 $archive", style = MaterialTheme.typography.bodySmall)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedIconButton({ settings = true }, Modifier.size(48.dp)) {
                            Icon(Icons.Outlined.Tune, "批次设置")
                        }
                        Button(
                            {
                                val missingDate =
                                    ready.any {
                                        !it.requestStarted &&
                                            it.fields.text("original_taken_at_local").isEmpty() &&
                                            OriginalMetadata.archiveFallback(it.fields) == null
                                    }
                                if (archive.isEmpty() && missingDate) confirmingWarning = true
                                else if (people.isEmpty()) confirmingPeople = true
                                else startUpload()
                            },
                            Modifier.weight(1f).heightIn(min = 48.dp),
                            shape = MaterialTheme.shapes.small,
                            enabled = candidates.isNotEmpty() && batchError.isEmpty(),
                        ) {
                            Text(
                                when {
                                    candidates.isNotEmpty() -> "上传 ${candidates.size} 项"
                                    readyItems.isNotEmpty() -> "请选择文件"
                                    else -> "等待准备"
                                }
                            )
                        }
                    }
                }
            }
        }
    }
    if (settings)
        MotionBottomSheet(
            onDismissRequest = {
                settings = false
                choosingBatch = false
            }
        ) { dismiss ->
            if (choosingBatch) {
                Column(Modifier.fillMaxWidth().fillMaxHeight(.8f)) {
                    PageBar("选择已有批次", { choosingBatch = false })
                    BatchesContent(model) { name ->
                        batch = name
                        choosingBatch = false
                    }
                }
            } else {
                Column(
                    Modifier.fillMaxWidth().fillMaxHeight(.85f).padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text("批次设置", style = MaterialTheme.typography.titleLarge)
                    Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Field("批次名称（选填）", batch) { batch = it }
                        if (batchError.isNotEmpty()) Text(batchError, color = MaterialTheme.colorScheme.error)
                        TextButton({ choosingBatch = true }) { Text("选已有批次") }
                        DateField("归档日期", archive) { archive = it }
                        Text("留空时按原件日期归档。", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        ToggleRow("边准备边上传", uploadWhilePreparing) { uploadWhilePreparing = it }
                        ToggleRow("允许通过外链分享", allowSharing) { allowSharing = it }
                        ToggleRow("仅管理员可见", adminsOnly) { adminsOnly = it }
                        Text("仅管理员可见的影像无法通过链接分享。", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        PeoplePicker(model, people, title = "关联人物与宠物", currentProfileId = account?.familyProfileId) {
                            people = it
                            queue.rememberChildren(it)
                        }
                    }
                    Button(
                        { dismiss {} },
                        Modifier.fillMaxWidth(),
                        enabled = batchError.isEmpty(),
                    ) {
                        Text("完成")
                    }
                }
            }
        }
    cancelling?.let { entry ->
        ConfirmDialog("取消任务", "取消 ${entry.name} 并释放本机原片缓存。", "取消任务", { cancelling = null }) {
            cancelling = null
            queue.cancel(entry.id)
        }
    }
    if (confirmingWarning)
        ConfirmDialog(
            "有影像缺少日期",
            "缺少日期的影像会归到「日期未知」。可在批次设置中指定日期。",
            "继续上传",
            { confirmingWarning = false },
        ) {
            confirmingWarning = false
            if (people.isEmpty()) confirmingPeople = true else startUpload()
        }
    if (confirmingPeople) MotionBottomSheet(onDismissRequest = { confirmingPeople = false }) { dismiss ->
        LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                PeoplePicker(model, people, title = "关联人物与宠物", currentProfileId = account?.familyProfileId) {
                    people = it
                }
            }
            item {
                Button({
                    dismiss { startUpload() }
                }, Modifier.fillMaxWidth()) {
                    Text(if (people.isEmpty()) "不关联，直接上传" else "关联并上传")
                }
            }
        }
    }
    if (clearHistory)
        ConfirmDialog("清除已结束记录", "清除本机任务记录。已归档的影像仍可在时间线中查看。", "清除记录", { clearHistory = false }) {
            clearHistory = false
            queue.clearFinished()
        }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun UploadProgressCard(active: List<UploadItem>, batch: List<UploadItem>, canPause: Boolean, onPause: () -> Unit) {
    val sending = active.firstOrNull { it.phase == "uploading" }
    val processed = batch.count { it.phase == "complete" || it.phase == "skipped" }
    val withBytes = batch.filter { it.phase != "skipped" }
    val sent = withBytes.sumOf { it.uploaded.coerceAtMost(it.size) }
    val total = withBytes.sumOf { it.size }.takeIf { it > 0 && withBytes.none { item -> item.preparing } }
    val fraction = total?.let { sent.toDouble() / it }
    val verify = sending != null && sending.size > 0 && sending.uploaded >= sending.size
    val sampledAt = sending?.speedUpdatedAt ?: 0L
    var freshSpeed by remember(sampledAt) { mutableStateOf(SystemClock.elapsedRealtime() - sampledAt < 3_000) }
    LaunchedEffect(sampledAt) {
        delay((3_000 - (SystemClock.elapsedRealtime() - sampledAt)).coerceAtLeast(0))
        freshSpeed = false
    }
    val rate = sending?.speed?.takeIf { it > 0 && freshSpeed && !verify }
    val statuses = listOf(
        active.count { it.phase == "uploading" } to "上传中",
        active.count { it.phase == "queued" || it.phase == "ready" } to "排队",
        active.count { it.phase == "waiting" } to "等待网络",
        active.count { it.preparing } to "准备中",
        batch.count { it.phase == "paused" } to "暂停",
    ).filter { it.first > 0 }.joinToString(" · ") { (count, label) -> "$label $count" }
    val canEstimate = withBytes.all { it.phase in listOf("uploading", "queued", "ready", "complete") }
    val remaining = if (rate != null && total != null && canEstimate) {
        val seconds = (total - sent + rate - 1) / rate
        when {
            seconds <= 0 -> null
            seconds < 60 -> "约剩 $seconds 秒"
            seconds < 3_600 -> "约剩 ${(seconds + 59) / 60} 分钟"
            seconds < 86_400 -> "约剩 ${(seconds + 3_599) / 3_600} 小时"
            else -> "约剩超过 1 天"
        }
    } else null
    Surface(shape = MaterialTheme.shapes.medium) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("上传进度", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(statuses, style = MaterialTheme.typography.bodySmall)
            if (batch.size > 1) Text("已处理 $processed/${batch.size} 项", style = MaterialTheme.typography.bodySmall)
            if (fraction != null) LinearProgressIndicator(progress = { fraction.toFloat() }, modifier = Modifier.fillMaxWidth())
            else if (active.isNotEmpty()) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (sent > 0 || total != null) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val amount = if (total != null) "${byteLabel(sent)} / ${byteLabel(total)}" else byteLabel(sent)
                    Text("已发送 $amount", style = MaterialTheme.typography.bodySmall)
                    if (fraction != null) Text("${(fraction * 100).toInt()}%", style = MaterialTheme.typography.bodySmall)
                }
            }
            if (verify) Text("正在校验原件", style = MaterialTheme.typography.bodySmall)
            else if (rate != null) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("${byteLabel(rate)}/秒", style = MaterialTheme.typography.bodySmall)
                    if (remaining != null) Text(remaining, style = MaterialTheme.typography.bodySmall)
                }
            }
            if (active.isNotEmpty()) {
                FilledTonalButton(onPause, Modifier.heightIn(min = 48.dp), enabled = canPause) {
                    Icon(Icons.Outlined.Pause, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("暂停上传")
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun UploadRow(
    entry: UploadItem,
    queue: UploadQueue,
    requestCancel: () -> Unit,
    showUploaded: (() -> Unit)?,
    expanded: Boolean,
    toggle: () -> Unit,
    preview: () -> Unit,
    included: Boolean = true,
    include: ((Boolean) -> Unit)? = null,
) {
    val operation = if (entry.confirmed) "上传" else "准备"
    Surface(shape = MaterialTheme.shapes.medium) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(48.dp).semantics { contentDescription = "预览 ${entry.name}" }
                    .clickable(role = Role.Button, onClick = preview), contentAlignment = Alignment.Center) {
                    UploadRowThumbnail(entry, queue.cachedOriginal(entry))
                }
                Spacer(Modifier.width(6.dp))
                Row(
                    Modifier.weight(1f).heightIn(min = 48.dp).semantics {
                        stateDescription = if (expanded) "已展开" else "已收起"
                    }.clickable(onClickLabel = if (expanded) "收起详情" else "展开详情", onClick = toggle),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        val detail = when {
                            entry.phase == "uploading" && entry.size > 0 -> "${entry.uploaded * 100 / entry.size}%"
                            entry.size > 0 -> byteLabel(entry.size)
                            entry.preparedBytes > 0 -> byteLabel(entry.preparedBytes)
                            else -> ""
                        }
                        Text(entry.name, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        val status = when (entry.phase) {
                            "ready" -> "已就绪"
                            "waiting" -> "等待网络"
                            "failed" -> "失败"
                            "skipped" -> "重复跳过"
                            else -> entry.label
                        }
                        Text(listOf(status, detail).filter(String::isNotBlank).joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            color = if (entry.phase == "failed") MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Icon(if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore, null, Modifier.size(18.dp))
                }
                if (include != null) Checkbox(included, include, modifier = Modifier.semantics { contentDescription = "选择 ${entry.name}" })
            }
            if (!expanded) return@Column
            HorizontalDivider()
            Text(entry.name, style = MaterialTheme.typography.bodyMedium)
            if (entry.size > 0 && entry.phase != "uploading") {
                Text(byteLabel(entry.size), style = MaterialTheme.typography.bodySmall)
            }
            if (entry.phase == "uploading") {
                LinearProgressIndicator(
                    progress = { (entry.uploaded.toFloat() / entry.size.coerceAtLeast(1)).coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(
                    if (entry.uploaded == entry.size) "正在校验原件"
                    else "已发送 ${byteLabel(entry.uploaded)} / ${byteLabel(entry.size)}",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            if (entry.phase == "ready") {
                val capture = entry.fields.text("original_taken_at_local")
                val archiveFallback = OriginalMetadata.archiveFallback(entry.fields)
                val offset =
                    entry.fields
                        .optionalInt("original_offset_minutes")
                        ?.let {
                            " · UTC${if (it < 0) "-" else "+"}${"%02d:%02d".format(kotlin.math.abs(it) / 60, kotlin.math.abs(it) % 60)}"
                        }
                        .orEmpty()
                val date =
                    when {
                        entry.requestStarted -> "沿用已提交的批次设置"
                        capture.isNotEmpty() ->
                            "${entry.fields.text("time_source", "原件拍摄") } ${capture.replace('T', ' ')}$offset"
                        archiveFallback != null ->
                            "${archiveFallback.second} ${archiveFallback.first.replace('T', ' ')}"
                        else -> "拍摄日期未知"
                    }
                Text(
                    date,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (entry.resources.size == 2)
                Text("实况照片", style = MaterialTheme.typography.labelSmall)
            if (entry.message.isNotBlank())
                Text(entry.message, style = MaterialTheme.typography.bodySmall)
            FlowRow {
                if (entry.transferring || entry.phase in listOf("selected", "preparing"))
                    TextButton({ queue.pause(entry.id) }) { Text("暂停$operation") }
                if (entry.phase in listOf("paused", "failed", "waiting"))
                    TextButton({ queue.resume(entry.id) }) {
                        Text(if (entry.phase == "failed") "重试$operation" else "继续$operation")
                    }
                if (entry.confirmed && !entry.terminal)
                    TextButton({ queue.restoreSelection(setOf(entry.id)) }) { Text("退回待上传") }
                if (!entry.terminal)
                    TextButton(requestCancel) { Text(if (entry.confirmed) "取消任务" else "取消选择") }
                if (showUploaded != null) TextButton(showUploaded) { Text("定位到归档") }
            }
        }
    }
}

@Suppress("DEPRECATION")
@Composable
private fun UploadRowThumbnail(entry: UploadItem, file: File?) {
    val video = entry.type == "video"
    val thumbnail by produceState<Bitmap?>(null, file, video) {
        value = if (video && file != null) withContext(Dispatchers.IO) {
            runCatching {
                if (Build.VERSION.SDK_INT >= 29) ThumbnailUtils.createVideoThumbnail(file, Size(128, 128), null)
                else ThumbnailUtils.createVideoThumbnail(file.path, android.provider.MediaStore.Video.Thumbnails.MINI_KIND)
            }.getOrNull()
        } else null
    }
    Surface(Modifier.size(44.dp), shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceVariant) {
        Box(contentAlignment = Alignment.Center) {
            Icon(when (entry.type) {
                "video" -> Icons.Outlined.Videocam
                "live_photo" -> Icons.Outlined.MotionPhotosOn
                else -> Icons.Outlined.Image
            }, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            if (video) thumbnail?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            else if (file != null) AsyncImage(file, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            if (thumbnail != null || entry.type == "live_photo" && file != null) {
                Surface(Modifier.align(Alignment.BottomEnd).padding(2.dp).size(16.dp), shape = CircleShape,
                    color = Color.Black.copy(alpha = .68f), contentColor = Color.White) {
                    Icon(if (video) Icons.Outlined.PlayArrow else Icons.Outlined.MotionPhotosOn, null,
                        Modifier.padding(2.dp))
                }
            }
        }
    }
}
