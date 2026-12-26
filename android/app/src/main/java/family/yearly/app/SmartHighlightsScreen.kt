package family.yearly.app

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

@Composable
internal fun HighlightList(model: AppModel, state: SmartOrganizationState, list: LazyListState, back: () -> Unit) {
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { if (state.stories.isEmpty() && state.moreStories == null) state.loadStories(model) }
    Column(Modifier.fillMaxSize()) {
        PageBar("为你精选", back, actions = {
            IconButton({ scope.launch { state.loadStories(model) } }, enabled = !state.loadingStories) {
                Icon(Icons.Outlined.Refresh, "重新读取相册")
            }
        })
        LazyColumn(Modifier.fillMaxSize(), state = list, verticalArrangement = Arrangement.spacedBy(16.dp), contentPadding = PaddingValues(16.dp)) {
            item {
                Text("同一天的照片按拍摄时间、地点和场景分组。你可以换掉推荐，也可以自己加选。",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            items(state.stories, key = { it.id }) { story ->
                Column(Modifier.fillMaxWidth().clickable { state.draft = HighlightDraft(story) },
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(story.title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                            Text("${smartDay(story.day)} · 从 ${story.shots.size} 项中推荐 ${story.recommended.size} 项",
                                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Icon(Icons.Outlined.ChevronRight, null)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                        val few = story.shots.filter { it.id in story.recommended }.take(3)
                        few.forEach { PreviewImage(model.api, it.media, Modifier.weight(1f).aspectRatio(1f)
                            .clip(RoundedCornerShape(4.dp)), showRetry = false) }
                        repeat(3 - few.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
                HorizontalDivider(Modifier.padding(top = 16.dp))
            }
            item {
                when {
                    state.loadingStories -> LinearProgressIndicator(Modifier.fillMaxWidth())
                    state.storyError.isNotEmpty() -> SmartFailure(state.storyError) {
                        scope.launch { state.loadStories(model, more = state.moreStories != null) }
                    }
                    state.stories.isEmpty() -> Text("这段时间没有新的精选。同一次活动有 3 张以上照片或视频时会推荐，保存过的精选可在整理记录里查看。")
                }
            }
            if (state.moreStories != null && !state.loadingStories) item {
                OutlinedButton({ scope.launch { state.loadStories(model, more = true) } }, Modifier.fillMaxWidth()) {
                    Text("查看更早的照片")
                }
            }
        }
    }
}

@Composable
internal fun SavedHighlights(model: AppModel, state: SmartOrganizationState, list: LazyListState, navigate: (Destination) -> Unit) {
    val scope = rememberCoroutineScope()
    LaunchedEffect(model.revision) { state.loadHistory(model) }
    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            SettingsAction("人物与宠物", "核对识别结果和候选", Icons.Outlined.Face) { navigate(Destination("face-review")) }
            HorizontalDivider()
            SettingsAction("自动整理记录", "查看、更正或撤回已确认的结果", Icons.Outlined.History) {
                navigate(Destination("organization-review", resource = "all"))
            }
            HorizontalDivider()
            Text("精选日记", Modifier.padding(top = 18.dp), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        }
        items(state.saved, key = { it.id }) { event ->
            Row(Modifier.fillMaxWidth().clickable { navigate(Destination("event", event)) }.heightIn(min = 70.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val id = event.raw.optionalInt("cover_media_id")
                val cover by produceState<Memory?>(null, id, model.revision) {
                    if (id != null) {
                        try { value = Memory(model.api.getObject("/media/$id")) }
                        catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
                        catch (_: Exception) { value = null }
                    }
                }
                val shape = Modifier.size(68.dp).clip(RoundedCornerShape(7.dp))
                cover?.let { PreviewImage(model.api, it, shape, showRetry = false) } ?:
                    Box(shape.background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
                        Icon(Icons.Outlined.Collections, null)
                    }
                Column(Modifier.weight(1f)) {
                    Text(event.title.removePrefix(SmartStory.PREFIX), style = MaterialTheme.typography.titleMedium)
                    val privacy = if (event.adminOnly) "仅管理员" else "家人可见"
                    Text("${smartDay(event.day)} · ${event.raw.ids("media_ids").size} 项 · $privacy",
                        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Icon(Icons.Outlined.ChevronRight, null)
            }
        }
        item {
            when {
                state.loadingHistory -> LinearProgressIndicator(Modifier.fillMaxWidth())
                state.historyError.isNotEmpty() -> SmartFailure(state.historyError) { scope.launch { state.loadHistory(model) } }
                state.saved.isEmpty() -> Text("保存的精选会出现在这里，也能从相册的对应日期打开。", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (state.historyPage != null && !state.loadingHistory) item {
            TextButton({ scope.launch { state.loadHistory(model, true) } }) { Text("更早的精选") }
        }
    }
}

@Composable
internal fun HighlightEditor(model: AppModel, state: SmartOrganizationState, edit: HighlightDraft, back: () -> Unit,
    navigate: (Destination) -> Unit) {
    val story = edit.story
    val check = edit.comparison
    var options by remember { mutableStateOf(false) }
    var rename by remember { mutableStateOf(false) }
    var tentative by remember { mutableStateOf(edit.name) }
    var save by remember { mutableStateOf(false) }
    val unit = if (story.shots.any { it.media.type == "video" }) "项" else "张"
    val grid = androidx.compose.foundation.lazy.grid.rememberLazyGridState()
    if (check != null) {
        HighlightCheck(model, edit, check, back, navigate)
        return
    }
    val displayed = remember(edit.showAll, edit.selected) {
        if (edit.showAll) story.shots else story.shots.filter { it.id in edit.selected }
    }
    val scope = rememberCoroutineScope()
    fun toggle(all: Boolean) { edit.showAll = all; scope.launch { grid.scrollToItem(0) } }
    fun startName() { tentative = edit.name; rename = true }
    Column(Modifier.fillMaxSize()) {
        PageBar("", back, actions = {
            Box {
                TextButton({ options = true }) { Text("调整") }
                DropdownMenu(options, { options = false }) {
                    DropdownMenuItem({ Text("修改名称") }, { options = false; startName() })
                    DropdownMenuItem({ Text("撤销上次选片") }, { options = false; edit.undo() }, enabled = edit.previous != null)
                    DropdownMenuItem({ Text("恢复推荐") }, { options = false; edit.update(story.recommended) },
                        enabled = edit.selected != story.recommended)
                    DropdownMenuItem({ Text("清空已选") }, { options = false; toggle(true); edit.update(emptySet()) },
                        enabled = edit.selected.isNotEmpty())
                }
            }
        })
        Column(Modifier.padding(horizontal = 16.dp)) {
            Row(Modifier.clickable { startName() }.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(edit.name, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold, maxLines = 2)
                Icon(Icons.Outlined.Edit, "修改名称", Modifier.padding(start = 8.dp).size(18.dp))
            }
            Text("${smartDay(story.day)} · 共 ${story.shots.size} $unit", color = MaterialTheme.colorScheme.onSurfaceVariant)
            Row(Modifier.fillMaxWidth().padding(vertical = 14.dp).clip(MaterialTheme.shapes.small)
                .background(MaterialTheme.colorScheme.surfaceVariant).padding(3.dp)) {
                listOf(false, true).forEach { all ->
                    val active = all == edit.showAll
                    Surface(Modifier.weight(1f), shape = MaterialTheme.shapes.small,
                        color = if (active) MaterialTheme.colorScheme.surface else Color.Transparent) {
                        TextButton({ toggle(all) }, Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                            Text(if (all) "全部 ${story.shots.size}" else "精选 ${edit.selected.size}",
                                fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                                color = if (active) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
        if (displayed.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            TextButton({ toggle(true) }) { Text("去全部照片里挑选") }
        } else LazyVerticalGrid(GridCells.Fixed(if (LocalDensity.current.fontScale > 1.6f) 2 else 3), Modifier.weight(1f), state = grid,
            contentPadding = PaddingValues(horizontal = 14.dp), verticalArrangement = Arrangement.spacedBy(3.dp),
            horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            items(displayed, key = { it.id }) { shot ->
                val count = story.series.getValue(shot.group).size
                val picked = shot.id in edit.selected
                Box(Modifier.aspectRatio(1f).clip(RoundedCornerShape(4.dp))) {
                    PreviewImage(model.api, shot.media, Modifier.fillMaxSize().clickable(onClickLabel =
                        if (count > 1) "比较 $count 张" else "查看照片") { edit.inspect(shot, displayed) }, showRetry = false)
                    if (count > 1) Row(Modifier.align(Alignment.BottomStart).padding(5.dp)
                        .background(Color.Black.copy(alpha = .62f), RoundedCornerShape(6.dp)).padding(horizontal = 6.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(Icons.Outlined.BurstMode, "同组照片", Modifier.size(15.dp), tint = Color.White)
                        Text("$count", color = Color.White, style = MaterialTheme.typography.labelMedium)
                    }
                    if (edit.showAll) SmartToggle(picked, Modifier.align(Alignment.TopEnd)) {
                        edit.update(if (picked) edit.selected - shot.id else edit.selected + shot.id)
                    }
                }
            }
        }
        val remaining = story.shots.size - edit.selected.size
        Text(if (remaining > 0) "其余 $remaining ${unit}仍在相册里" else "原片都会保留",
            Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        Button({ edit.error = ""; save = true }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).heightIn(min = 48.dp),
            shape = MaterialTheme.shapes.small, enabled = edit.selected.isNotEmpty() && !edit.saving) { Text("保存这组精选") }
    }
    if (rename) AlertDialog(onDismissRequest = { rename = false }, title = { Text("精选名称") },
        text = { Field("名称", tentative) { tentative = it } },
        dismissButton = { TextButton({ rename = false }) { Text("取消") } },
        confirmButton = { TextButton({ edit.name = tentative.trim(); rename = false }, enabled = tentative.isNotBlank()) { Text("完成") } })
    if (save) SaveHighlights(model, state, edit) { save = false }
}

@Composable
private fun SaveHighlights(model: AppModel, state: SmartOrganizationState, edit: HighlightDraft, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var allowed by remember { mutableStateOf(false) }
    val locked = edit.story.shots.any { it.id in edit.selected && it.media.sharingLocked }
    AlertDialog(onDismissRequest = { if (!edit.saving) close() }, title = { Text("保存为精选日记") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Field("精选名称", edit.name, enabled = !edit.saving) { edit.name = it }
            Text("${smartDay(edit.story.day)} · ${edit.selected.size} 项")
            ToggleRow("家人可见并可通过外链分享", allowed, enabled = !locked && !edit.saving) { allowed = it }
            Text(when {
                locked -> "含受限影像，这组精选仅管理员可见。"
                allowed -> "允许通过分享链接查看，不会自动创建或发送链接。"
                else -> "仅管理员可见，保存后可以在整理记录中编辑。"
            }, style = MaterialTheme.typography.bodySmall)
            if (edit.error.isNotEmpty()) Text(edit.error, color = MaterialTheme.colorScheme.error)
        }
    }, confirmButton = {
        TextButton({ scope.launch { state.save(model, edit, allowed) } }, enabled = !edit.saving && edit.name.isNotBlank()) {
            Text(if (edit.saving) "保存中…" else "保存")
        }
    }, dismissButton = { TextButton(close, enabled = !edit.saving) { Text("取消") } })
}

@Composable
private fun HighlightCheck(model: AppModel, edit: HighlightDraft, check: ShotCheck, back: () -> Unit, navigate: (Destination) -> Unit) {
    val shots = check.shots
    val shot = shots[check.index]
    val best = shots.indexOfFirst { it.id in edit.story.recommended }.takeIf { it >= 0 }
        ?: shots.indices.maxWith(compareBy<Int> { shots[it].score }.thenBy { -shots[it].id })
    val title = when {
        !check.series -> "查看照片"
        shots.map { it.media.primary?.sha256.orEmpty() }.distinct().singleOrNull()?.isNotBlank() == true -> "重复选片"
        else -> "连拍选片"
    }
    val included = shot.id in edit.selected
    val media = remember(shots) { shots.map { it.media } }
    fun select(index: Int) { edit.comparison = check.copy(index = index) }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        SmartCheckBar(title, check.index, shots.size, back)
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            SmartViewer(model, media, check.index, ::select) {
                navigate(Destination("media", it, collection = media))
            }
            if (check.series) {
                TextButton({ select(best) }) {
                    Icon(Icons.Outlined.AutoAwesome, null)
                    Text("推荐第 ${best + 1} 张", Modifier.padding(start = 6.dp), style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold)
                }
                Text(shots[best].reason, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else Text(shot.reason, style = MaterialTheme.typography.titleMedium)
            SmartStrip(model, media, check.index, ::select)
        }
        Text("只换精选，原片都保留", Modifier.padding(top = 10.dp), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        Button({
            edit.update(when {
                check.series -> edit.story.replace(check.initial, shot, edit.selected)
                included -> edit.selected - shot.id
                else -> edit.selected + shot.id
            })
            edit.comparison = null
        }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).heightIn(min = 48.dp),
            shape = MaterialTheme.shapes.small) {
            Text(if (check.series) "选这张" else if (included) "移出精选" else "加入精选")
        }
    }
}
