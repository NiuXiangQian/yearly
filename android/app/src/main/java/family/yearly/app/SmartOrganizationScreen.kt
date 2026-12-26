package family.yearly.app

import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil.compose.AsyncImage
import java.time.LocalDate
import kotlinx.coroutines.launch
import org.json.JSONObject

internal fun smartDay(day: String): String {
    val date = runCatching { LocalDate.parse(day) }.getOrNull() ?: return day
    val year = if (date.year == LocalDate.now().year) "" else "${date.year}年"
    return "${year}${date.monthValue}月${date.dayOfMonth}日"
}

@Composable
internal fun PhotoAssistantScreen(
    model: AppModel,
    state: SmartOrganizationState,
    navigate: (Destination) -> Unit,
    close: () -> Unit,
) {
    val account by model.api.account.collectAsStateWithLifecycle()
    if (account?.admin != true) {
        Column { PageBar("整理", close); Text("请使用管理员账号整理照片。", Modifier.padding(16.dp)) }
        return
    }
    val back = { state.back(close) }
    BackHandler { back() }
    val pendingList = rememberLazyListState()
    val savedList = rememberLazyListState()
    val storiesList = rememberLazyListState()
    val review = state.review
    val edit = state.draft
    LaunchedEffect(model.revision) { state.loadQueue(model) }
    when {
        review != null -> key(review.items.first().key) { IdentityCheck(model, state, review, back, navigate) }
        edit != null -> HighlightEditor(model, state, edit, back, navigate)
        state.showStories -> HighlightList(model, state, storiesList, back)
        else -> Column(Modifier.fillMaxSize()) {
            OrganizationBar(state, navigate, back)
            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                AlbumShortcut(if (state.count > 0) "待确认 ${state.count}" else "待确认", !state.records) { state.records = false }
                AlbumShortcut("整理记录", state.records) { state.records = true }
                Spacer(Modifier.weight(1f))
                val scope = rememberCoroutineScope()
                IconButton({
                    scope.launch { if (state.records) state.loadHistory(model) else state.loadQueue(model, 2) }
                }, enabled = !state.loading && !state.submitting && !state.loadingHistory) { Icon(Icons.Outlined.Refresh, "刷新整理") }
            }
            HorizontalDivider()
            if (state.records) SavedHighlights(model, state, savedList, navigate)
            else PendingList(model, state, pendingList, navigate)
        }
    }
}

@Composable
private fun OrganizationBar(state: SmartOrganizationState, navigate: (Destination) -> Unit, back: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    PageBar("整理", back, actions = {
        TextButton({ state.showStories = true }, enabled = !state.submitting) { Text("精选", fontWeight = FontWeight.Bold) }
        Box {
            IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "更多整理工具") }
            DropdownMenu(menu, { menu = false }) {
                listOf("手动整理到相册" to "album-curation", "疑似重复" to "duplicate-review",
                    "核对和更正记录" to "organization-review", "自动整理设置" to "organization-settings").forEach { (label, route) ->
                    DropdownMenuItem({ Text(label) }, {
                        menu = false
                        navigate(Destination(route, resource = if (route == "organization-review") "all" else ""))
                    })
                }
            }
        }
    })
}

@Composable
private fun PendingList(model: AppModel, state: SmartOrganizationState, list: LazyListState, navigate: (Destination) -> Unit) {
    val scope = rememberCoroutineScope()
    val parts = remember(state.subjects, state.skipped) { organizeSubjects(state.subjects.filterNot { it.key in state.skipped }) }
    val deferred = state.subjects.count { it.key in state.skipped }
    val busy = state.loading || state.submitting
    fun move(step: Int) { scope.launch { state.loadQueue(model, step); list.scrollToItem(0) } }
    LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        if (busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
        if (state.error.isNotEmpty()) item { SmartFailure(state.error) { move(0) } }
        if (state.notice.isNotEmpty()) item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(state.notice, Modifier.weight(1f), color = MaterialTheme.colorScheme.primary)
                TextButton({ state.records = true }) { Text("查看记录") }
            }
        }
        items(parts.groups, key = { group -> group.joinToString("|") { it.key } }) { group ->
            ReviewGroupCard(model, state, group, !busy) { selected, profile ->
                scope.launch { state.confirm(model, selected, profile); list.scrollToItem(0) }
            }
            HorizontalDivider(Modifier.padding(top = 16.dp))
        }
        if (parts.singles.isNotEmpty()) item {
            val singles = parts.singles
            Row(Modifier.fillMaxWidth().clickable(enabled = !busy) { state.review = SubjectCheck(singles, 0) }.heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(if (singles.size == 1) "这张需要看一下" else "这 ${singles.size} 项需要看一下",
                    Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                Icon(Icons.Outlined.ChevronRight, null)
            }
            SubjectGrid(model, state, singles.take(6), enabled = !busy,
                open = { state.review = SubjectCheck(singles, it) }, more = (singles.size - 6).coerceAtLeast(0))
        }
        if (parts.groups.isEmpty() && parts.singles.isEmpty() && !busy && state.error.isBlank()) item {
            Column(Modifier.fillMaxWidth().padding(vertical = 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(if (deferred > 0) Icons.Outlined.Schedule else Icons.Outlined.CheckCircle, null, Modifier.size(40.dp),
                    tint = MaterialTheme.colorScheme.primary)
                Text(when { deferred > 0 -> "其余的留到稍后"; state.count > 0 -> "这页已核对完"; else -> "暂无待确认的照片" },
                    Modifier.padding(top = 8.dp), style = MaterialTheme.typography.titleMedium)
            }
        }
        if (deferred > 0) item {
            TextButton({ state.skipped = emptySet() }, enabled = !busy) { Text("继续核对已跳过的 $deferred 项") }
        }
        if (state.canGoNext || state.canGoBack) item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                OutlinedButton({ move(-1) }, enabled = !busy && state.canGoBack) { Text("上一页") }
                OutlinedButton({ move(1) }, enabled = !busy && state.canGoNext) { Text("下一页") }
            }
        }
        item {
            HorizontalDivider()
            SettingsAction("为你精选", "按日期和场景分组，从连拍中挑出喜欢的一张", Icons.Outlined.AutoAwesome) { state.showStories = true }
            SettingsAction("疑似重复", "对比相似照片和视频", Icons.Outlined.Compare) { navigate(Destination("duplicate-review")) }
            SettingsAction("手动整理到相册", "选照片，再选择家人或宠物", Icons.Outlined.Collections) { navigate(Destination("album-curation")) }
            SettingsAction("自动整理设置", "设置谁可以自动归类", Icons.Outlined.Tune) { navigate(Destination("organization-settings")) }
        }
    }
}

@Composable
internal fun SmartFailure(text: String, retry: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(text, Modifier.weight(1f), color = MaterialTheme.colorScheme.error)
        TextButton(retry) { Text("重试") }
    }
}

@Composable
private fun ReviewGroupCard(model: AppModel, state: SmartOrganizationState, group: List<PendingSubject>,
    enabled: Boolean, confirm: (List<PendingSubject>, Profile) -> Unit) {
    val first = group.first()
    val id = group.joinToString("|") { it.key }
    val family = state.profiles.filter(first::eligible)
    val profile = family.firstOrNull { it.id == (state.people[id] ?: first.profile) }
    val selected = group.filterNot { it.key in state.unchecked }
    val dates = group.map { it.media.day }.distinct()
    val place = group.mapNotNull { it.media.raw.text("location_name").ifBlank { SmartStory.label(it.media) } }.distinct().singleOrNull()
    val unit = if (group.any { it.media.type == "video" }) "项" else "张"
    var picker by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (profile != null) SmartPortrait(model, profile, first, Modifier.size(54.dp))
            Column(Modifier.weight(1f)) {
                Text(if (profile == null) "这 ${group.size} ${unit}是同一个人吗？" else "这 ${group.size} ${unit}里都有${profile.label}吗？",
                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                Text(listOfNotNull(if (dates.size == 1) smartDay(dates[0]) else "${dates.size} 天", place).joinToString(" · "),
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TextButton({ picker = true }, enabled = enabled) { Text(if (first.pet) "换宠物" else if (profile == null) "选人" else "换人") }
        }
        SubjectGrid(model, state, group, enabled, { state.review = SubjectCheck(group, it, profile?.id, continuous = false) }, selectable = true)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            TextButton({ state.skipped += group.map { it.key } }, enabled = enabled) { Text("稍后") }
            Button({ if (profile == null) picker = true else confirm(selected, profile) }, Modifier.weight(1f).heightIn(min = 48.dp),
                shape = MaterialTheme.shapes.small, enabled = enabled && selected.isNotEmpty()) {
                Text(if (profile != null) "加入${profile.label}相册 · ${selected.size} $unit" else "选择家人")
            }
        }
    }
    if (picker) SmartProfileDialog(model, family, profile, first.pet, { picker = false }) { state.people += id to it.id }
}

@Composable
private fun SubjectGrid(model: AppModel, state: SmartOrganizationState, items: List<PendingSubject>,
    enabled: Boolean, open: (Int) -> Unit, selectable: Boolean = false, more: Int = 0) {
    val cols = if (LocalDensity.current.fontScale > 1.5f || items.size <= 2) 2 else 3
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        items.chunked(cols).forEachIndexed { r, row ->
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                row.forEachIndexed { c, s ->
                    Box(Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(4.dp))) {
                        PreviewImage(model.api, s.media, Modifier.fillMaxSize().clickable(enabled = enabled,
                            onClickLabel = "放大核对") { open(r * cols + c) }, showRetry = false)
                        val checked = s.key !in state.unchecked
                        if (selectable && !checked) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = .35f)))
                        if (s.pet || s.media.type == "video" || state.subjects.any { it.media.id == s.media.id && it.key != s.key })
                            SmartCrop(s.thumbnail, Modifier.align(Alignment.BottomStart).padding(4.dp).size(36.dp)
                                .clip(RoundedCornerShape(6.dp)).border(1.dp, Color.White, RoundedCornerShape(6.dp)))
                        if (selectable) SmartToggle(checked, Modifier.align(Alignment.TopEnd), enabled) {
                            state.unchecked = if (checked) state.unchecked + s.key else state.unchecked - s.key
                        }
                        if (more > 0 && s == items.last()) Text("+$more", Modifier.align(Alignment.BottomEnd)
                            .padding(5.dp).background(Color.Black.copy(alpha = .64f), CircleShape).padding(8.dp), color = Color.White)
                    }
                }
                repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
internal fun SmartToggle(checked: Boolean, modifier: Modifier, enabled: Boolean = true, action: () -> Unit) {
    IconButton(action, modifier.size(48.dp).semantics { selected = checked }, enabled = enabled) {
        Box(Modifier.size(25.dp).background(if (checked) MaterialTheme.colorScheme.primary else Color.Black.copy(alpha = .34f), CircleShape)
            .border(2.dp, Color.White, CircleShape).semantics { contentDescription = if (checked) "取消选择" else "选择照片" },
            contentAlignment = Alignment.Center) {
            if (checked) Icon(Icons.Outlined.Check, null, Modifier.size(17.dp), tint = MaterialTheme.colorScheme.onPrimary)
        }
    }
}

@Composable
private fun SmartCrop(source: String, modifier: Modifier) {
    val bytes = remember(source) { runCatching { Base64.decode(source.substringAfter(','), Base64.DEFAULT) }.getOrNull() }
    AsyncImage(bytes, "识别区域", modifier, contentScale = ContentScale.Crop)
}

@Composable
private fun SmartPortrait(model: AppModel, profile: Profile, item: PendingSubject, modifier: Modifier) {
    val source = item.candidates.firstOrNull { it.optionalInt("child_id") == profile.id }?.text("reference_thumbnail")
    if (source.isNullOrBlank()) FamilyPortrait(model, profile, modifier, CircleShape)
    else SmartCrop(source, modifier.clip(CircleShape))
}

@Composable
private fun SmartProfileDialog(model: AppModel, family: List<Profile>, profile: Profile?, pet: Boolean, close: () -> Unit, choose: (Profile) -> Unit) {
    AlertDialog(onDismissRequest = close, title = { Text(if (pet) "选择宠物" else "选择人物") }, text = {
        if (family.isEmpty()) Text(if (pet) "请先添加狗狗资料。" else "请先添加家人资料。")
        else Column(Modifier.verticalScroll(rememberScrollState())) {
            PeoplePicker(model, setOfNotNull(profile?.id), family, title = "家人相册", single = true, quickLimit = 6) { picked ->
                family.firstOrNull { it.id in picked }?.let { choose(it); close() }
            }
        }
    }, confirmButton = { TextButton(close) { Text("关闭") } })
}

@Composable
private fun IdentityCheck(model: AppModel, state: SmartOrganizationState, review: SubjectCheck, back: () -> Unit, navigate: (Destination) -> Unit) {
    val subject = review.items[review.index]
    val family = state.profiles.filter(subject::eligible)
    val selected = family.firstOrNull { it.id == (state.people[subject.key] ?: review.preferred ?: subject.profile) }
    val candidates = subject.candidates.mapNotNull { candidate -> family.firstOrNull { it.id == candidate.optionalInt("child_id") } }
    val choices = (listOfNotNull(selected?.takeIf { it !in candidates }) + candidates.ifEmpty { family.take(3) }).distinctBy { it.id }
    var picker by remember(subject.key) { mutableStateOf(false) }
    val busy = state.submitting || state.loading
    val scope = rememberCoroutineScope()
    fun choose(index: Int) {
        if (!busy) { state.review = review.copy(index = index); state.error = "" }
    }
    val media = remember(review.items) { review.items.map { it.media } }
    Column(Modifier.fillMaxSize()) {
        SmartCheckBar(if (subject.pet) "核对宠物" else "核对人物", review.total - review.items.size + review.index, review.total, back)
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            SmartViewer(model, media, review.index, ::choose, review.items, enabled = !busy) {
                val row = JSONObject(it.raw.toString())
                if (subject.row.has("frame_seconds")) row.put("search_hit_seconds", subject.row.opt("frame_seconds"))
                navigate(Destination("media", Memory(row), collection = listOf(Memory(row))))
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (subject.box == null || subject.media.type == "video" || subject.media.raw.optInt("width") <= 0)
                    SmartCrop(subject.thumbnail, Modifier.size(54.dp).clip(MaterialTheme.shapes.small))
                Text(selected?.let { "这是${it.label}吗？" } ?: (if (subject.pet) "这是哪只宠物？" else "这是谁？"),
                    style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            }
            LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                items(choices, key = { it.id }) { profile ->
                    val picked = profile.id == selected?.id
                    Column(Modifier.clickable(enabled = !busy) { state.people += subject.key to profile.id }
                        .semantics { this.selected = picked }, horizontalAlignment = Alignment.CenterHorizontally) {
                        Box(Modifier.size(78.dp).border(2.dp, if (picked) MaterialTheme.colorScheme.primary else Color.Transparent, CircleShape)) {
                            SmartPortrait(model, profile, subject, Modifier.fillMaxSize().padding(4.dp))
                            if (picked) Icon(Icons.Outlined.Check, "已选", Modifier.align(Alignment.BottomEnd)
                                .size(24.dp).background(MaterialTheme.colorScheme.primary, CircleShape).padding(4.dp),
                                tint = MaterialTheme.colorScheme.onPrimary)
                        }
                        Text(profile.label, Modifier.padding(top = 5.dp), style = MaterialTheme.typography.bodyMedium)
                    }
                }
                item {
                    Column(Modifier.clickable(enabled = !busy) { picker = true }, horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(Icons.Outlined.Add, null, Modifier.size(78.dp).padding(4.dp)
                            .background(MaterialTheme.colorScheme.surfaceVariant, CircleShape).padding(18.dp), tint = MaterialTheme.colorScheme.primary)
                        Text(if (subject.pet) "其他宠物" else "其他人", Modifier.padding(top = 5.dp), style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
            if (media.size > 1) SmartStrip(model, media, review.index, ::choose)
        }
        if (state.error.isNotEmpty()) Text(state.error, Modifier.padding(horizontal = 16.dp), color = MaterialTheme.colorScheme.error)
        else if (review.feedback.isNotEmpty()) Text(review.feedback, Modifier.padding(horizontal = 16.dp),
            color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodySmall)
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton({
                state.skipped += subject.key
                if (review.index == review.items.lastIndex) state.review = null else choose(review.index + 1)
            }, enabled = !busy) { Text("不确定") }
            Button({
                if (selected == null) picker = true else scope.launch { state.confirm(model, listOf(subject), selected) }
            }, Modifier.weight(1f).heightIn(min = 48.dp), enabled = !busy, shape = MaterialTheme.shapes.small) {
                Text(if (state.submitting) "正在保存…" else selected?.let { "确认是${it.label}" } ?: "选择档案")
            }
        }
    }
    if (picker) SmartProfileDialog(model, family, selected, subject.pet, { picker = false }) { state.people += subject.key to it.id }
}

@Composable
internal fun SmartCheckBar(title: String, index: Int, count: Int, back: () -> Unit) {
    PageBar(title, back, actions = {
        Text("${index + 1} / $count", Modifier.padding(end = 14.dp), style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    })
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun SmartViewer(model: AppModel, media: List<Memory>, index: Int, choose: (Int) -> Unit,
    subjects: List<PendingSubject>? = null, enabled: Boolean = true, inspect: (Memory) -> Unit) {
    val pager = rememberPagerState(initialPage = index) { media.size }
    LaunchedEffect(index) { if (pager.settledPage != index) pager.scrollToPage(index) }
    LaunchedEffect(pager.settledPage) { if (pager.settledPage != index) choose(pager.settledPage) }
    HorizontalPager(pager, Modifier.fillMaxWidth().aspectRatio(1.12f), userScrollEnabled = enabled) { i ->
        val item = media[i]
        val video = item.type == "video"
        Box(Modifier.fillMaxSize().clickable(enabled = enabled, onClickLabel = if (video) "播放视频" else "查看原图") { inspect(item) },
            contentAlignment = Alignment.Center) {
            PreviewImage(model.api, item, Modifier.fillMaxSize(), purpose = if (video) "thumbnail" else "preview",
                contentScale = ContentScale.Fit, showBadge = false)
            val box = subjects?.get(i)?.box
            val w = item.raw.optInt("width")
            val h = item.raw.optInt("height")
            if (video) Icon(Icons.Outlined.PlayCircle, "播放", Modifier.size(52.dp).background(Color.Black.copy(alpha = .48f), CircleShape), tint = Color.White)
            else if (box != null && w > 0 && h > 0 && box[2] > 0 && box[3] > 0) Canvas(Modifier.fillMaxSize()) {
                val scale = minOf(size.width / w, size.height / h)
                val x = (size.width - scale * w) / 2 + box[0] * scale * w
                val y = (size.height - scale * h) / 2 + box[1] * scale * h
                val extent = Size(box[2] * w * scale, box[3] * h * scale)
                drawRoundRect(Color.Black.copy(alpha = .4f), Offset(x, y), extent, CornerRadius(12.dp.toPx()), style = Stroke(4.dp.toPx()))
                drawRoundRect(Color.White, Offset(x, y), extent, CornerRadius(12.dp.toPx()), style = Stroke(2.dp.toPx()))
            }
        }
    }
}

@Composable
internal fun SmartStrip(model: AppModel, media: List<Memory>, index: Int, choose: (Int) -> Unit) {
    val row = rememberLazyListState()
    LaunchedEffect(index) {
        if (row.layoutInfo.visibleItemsInfo.none { it.index == index }) row.scrollToItem((index - 1).coerceAtLeast(0))
    }
    LazyRow(state = row, horizontalArrangement = Arrangement.spacedBy(5.dp), contentPadding = PaddingValues(horizontal = 14.dp)) {
        itemsIndexed(media) { i, item ->
            PreviewImage(model.api, item, Modifier.size(66.dp).clip(RoundedCornerShape(7.dp))
                .border(2.dp, if (index == i) MaterialTheme.colorScheme.primary else Color.Transparent, RoundedCornerShape(7.dp))
                .clickable { choose(i) }.semantics { selected = i == index; contentDescription = "第 ${i + 1} 项" }
                .padding(3.dp).clip(RoundedCornerShape(4.dp)), showBadge = false, showRetry = false)
        }
    }
}
