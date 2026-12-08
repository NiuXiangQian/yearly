package family.yearly.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle

private enum class UploadStage(val title: String) {
    Selection("待上传"),
    Transfers("上传任务"),
    History("已结束"),
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun UploadScreen(
    model: AppModel,
    requestedDay: String,
    consumeDay: () -> Unit,
    showRecent: () -> Unit,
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
    val active = transfers.filter { it.transferring }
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
    var cancelling by remember { mutableStateOf<UploadItem?>(null) }
    var confirmingWarning by remember { mutableStateOf(false) }
    var confirmingPeople by remember { mutableStateOf(false) }
    val uploadPreferences = model.getApplication<YearlyApplication>().getSharedPreferences("upload-preferences", 0)
    val notificationRequest = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    var clearHistory by remember { mutableStateOf(false) }
    var uploadGroup by rememberSaveable { mutableStateOf<Set<String>>(emptySet()) }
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
        else model.error = "请在系统设置中允许 Yearly 读取相册，或使用「从文件导入原片」。"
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
    Column(Modifier.fillMaxSize()) {
        PageBar(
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
                                        { Text("从文件导入原片") },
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
                                    if (active.isNotEmpty())
                                        DropdownMenuItem(
                                            { Text("暂停上传") },
                                            {
                                                menu = false
                                                active.forEach { queue.pause(it.id) }
                                            },
                                        )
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
                                )
                                Text(
                                    "${counts[option.ordinal]} 项",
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
                    EmptyState("还没有待上传的影像", "从系统相册选择照片与视频，或从文件导入原片。")
                    Button(
                        pickPhotos,
                        Modifier.fillMaxWidth().heightIn(min = 48.dp),
                        shape = MaterialTheme.shapes.small,
                    ) {
                        Icon(Icons.Outlined.AddPhotoAlternate, null)
                        Spacer(Modifier.width(8.dp))
                        Text("选择照片与视频")
                    }
                    TextButton(pickFiles, Modifier.fillMaxWidth()) { Text("从文件导入原片") }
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
                                "已读取 ${byteLabel(bytes)} · 正在提取与校验",
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                    }
                }
            if (stage == UploadStage.Transfers && active.isNotEmpty())
                item {
                    val total = active.sumOf { it.size }
                    val sent = active.sumOf { it.uploaded }
                    val currentSpeed = active.sumOf { it.speed }
                    val fraction =
                        if (total > 0L) (sent.toDouble() / total).coerceIn(0.0, 1.0) else 0.0
                    Surface(shape = MaterialTheme.shapes.medium) {
                        Column(
                            Modifier.fillMaxWidth().padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                "上传进度",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                            )
                            LinearProgressIndicator(
                                progress = { fraction.toFloat() },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Text(
                                "已发送 ${byteLabel(sent)} / ${byteLabel(total)} · ${(fraction * 100).toInt()}%"
                            )
                            val preparingCount = active.count { it.preparing }
                            if (preparingCount > 0) Text("$preparingCount 项正在准备原片")
                            if (sent >= total && total > 0 && preparingCount == 0) Text("正在等待服务端校验原件")
                            else if (currentSpeed > 0)
                                Text(
                                    "${byteLabel(currentSpeed)}/s · 按当前速率约需 ${(total - sent + currentSpeed - 1) / currentSpeed} 秒传输",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                        }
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
                                Text("$operation$status ${interrupted.size} 项")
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
                            )
                        }
                }
            }
            if (stage == UploadStage.Selection) {
                items(preparing, key = { it.id }) { entry ->
                    UploadRow(entry, queue, { cancelling = entry }, archiveAction(entry),
                        entry.id !in excludedReady,
                        include = if (uploadWhilePreparing) ({ included ->
                            excludedReady = if (included) excludedReady - entry.id else excludedReady + entry.id
                        }) else null,
                    )
                }
                if (readyItems.isNotEmpty()) item("ready") {
                    Text("已就绪 ${readyItems.size} 项", style = MaterialTheme.typography.titleMedium)
                }
                items(readyItems, key = { it.id }) { entry ->
                    UploadRow(entry, queue, { cancelling = entry }, archiveAction(entry), entry.id !in excludedReady) { included ->
                        excludedReady = if (included) excludedReady - entry.id else excludedReady + entry.id
                    }
                }
            }
            if (stage == UploadStage.Transfers) {
                items(active, key = { it.id }) {
                    UploadRow(it, queue, { cancelling = it }, archiveAction(it))
                }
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
                                Text(
                                    "${completed} 项上传成功 · ${finished.count { it.phase == "skipped" }} 项重复跳过 · ${finished.count { it.phase == "cancelled" }} 项已取消"
                                )
                                TextButton({ stageChoice = UploadStage.History }) {
                                    Text("查看已结束任务")
                                }
                            }
                        }
                    }
                } else if (transfers.isEmpty()) item { EmptyState("暂无上传任务", "在待上传中选择原片并开始上传。") }
                if (transfers.isEmpty())
                    item { TextButton({ stageChoice = UploadStage.Selection }) { Text("前往待上传") } }
            }
            if (stage == UploadStage.History) {
                if (history.isEmpty()) item { EmptyState("暂无已结束的任务") }
                items(history, key = { it.id }) {
                    UploadRow(it, queue, { cancelling = it }, archiveAction(it))
                }
                if (history.any { it.phase == "complete" })
                    item { TextButton(showRecent) { Text("查看最近上传") } }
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
                        TextButton({ settings = true }, Modifier.weight(1f).heightIn(min = 48.dp)) {
                            Text("批次设置")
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
                            Modifier.weight(1.4f).heightIn(min = 48.dp),
                            shape = MaterialTheme.shapes.small,
                            enabled = candidates.isNotEmpty() && batchError.isEmpty(),
                        ) {
                            Text(
                                when {
                                    uploadWhilePreparing && candidates.isNotEmpty() -> "边准备边上传 ${candidates.size} 项"
                                    ready.isNotEmpty() -> "上传 ${ready.size} 项"
                                    readyItems.isNotEmpty() -> "请选择原片"
                                    else -> "等待原片就绪"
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
                    Modifier.fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text("批次设置", style = MaterialTheme.typography.titleLarge)
                    Field("批次名称（可留空）", batch) { batch = it }
                    if (batchError.isNotEmpty())
                        Text(batchError, color = MaterialTheme.colorScheme.error)
                    TextButton({ choosingBatch = true }) { Text("选择已有批次") }
                    DateField("本批归档日期", archive) { archive = it }
                    Text(
                        "留空按原文件日期归档。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    ToggleRow("边准备边上传", uploadWhilePreparing) { uploadWhilePreparing = it }
                    ToggleRow("允许分享", allowSharing) { allowSharing = it }
                    ToggleRow("仅管理员可见", adminsOnly) { adminsOnly = it }
                    Text(
                        "仅管理员可见的影像不会出现在分享链接里。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    PeoplePicker(model, people, title = "关联人物与宠物", currentProfileId = account?.familyProfileId) {
                        people = it
                        queue.rememberChildren(it)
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
            "未读取到日期的原片将归档到日期未知。可以在批次设置里指定归档日期。",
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
private fun UploadRow(
    entry: UploadItem,
    queue: UploadQueue,
    requestCancel: () -> Unit,
    showUploaded: (() -> Unit)?,
    included: Boolean = true,
    include: ((Boolean) -> Unit)? = null,
) {
    val operation = if (entry.confirmed) "上传" else "准备"
    val capture = entry.fields.text("original_taken_at_local")
    val archiveFallback = OriginalMetadata.archiveFallback(entry.fields)
    Surface(shape = MaterialTheme.shapes.medium) {
        Column(
            Modifier.fillMaxWidth().padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            if (include == null) Text(entry.name, style = MaterialTheme.typography.titleSmall)
            else
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        entry.name,
                        Modifier.weight(1f),
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Checkbox(
                        included,
                        include,
                        modifier = Modifier.semantics { contentDescription = "选择 ${entry.name}" },
                    )
                }
            Text(
                "${entry.label} · ${if (entry.resources.isNotEmpty()) byteLabel(entry.size) else "已读取 ${byteLabel(entry.preparedBytes)}"}",
                style = MaterialTheme.typography.bodySmall,
                color =
                    if (entry.phase == "failed") MaterialTheme.colorScheme.error
                    else MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (entry.phase == "uploading") {
                LinearProgressIndicator(
                    progress = {
                        (entry.uploaded.toFloat() / entry.size.coerceAtLeast(1)).coerceIn(0f, 1f)
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                Text(
                    if (entry.uploaded == entry.size) "等待服务端完整性校验"
                    else "已发送 ${byteLabel(entry.uploaded)} / ${byteLabel(entry.size)}",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            if (entry.phase == "ready") {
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
                Text("实况 · 照片与配对视频", style = MaterialTheme.typography.labelSmall)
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
