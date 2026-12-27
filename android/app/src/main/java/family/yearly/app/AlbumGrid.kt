package family.yearly.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.time.Duration
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

@Composable
internal fun AlbumHeading(title: String, actions: @Composable RowScope.() -> Unit = {}) {
    val large = LocalDensity.current.fontScale > 1.45f
    Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 8.dp, top = 6.dp)) {
        Row(Modifier.heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f).semantics { heading() },
                style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
            if (!large) actions()
        }
        if (large) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically, content = actions)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AlbumDate(
    day: String,
    items: List<Memory>,
    splitAges: List<DayAge>?,
    modifier: Modifier = Modifier,
    includeYear: Boolean = true,
) {
    val labels = remember(day, includeYear) {
        val date = runCatching { LocalDate.parse(day) }.getOrNull()
        val format = if (includeYear && date?.year != LocalDate.now().year) "yyyy年M月d日" else "M月d日"
        (date?.format(DateTimeFormatter.ofPattern(format, Locale.CHINA)) ?: day) to
            date?.format(DateTimeFormatter.ofPattern("EEE", Locale.CHINA)).orEmpty()
    }
    val large = LocalDensity.current.fontScale > 1.25f
    val ages = splitAges ?: remember(items) { DayAge.summarize(items) }
    val caption = listOf(labels.second, "${items.size} 项").filter { it.isNotBlank() }.joinToString(" · ")
    FlowRow(
        modifier.heightIn(min = if (ages.isEmpty()) 44.dp else 48.dp).wrapContentHeight().semantics(mergeDescendants = true) { heading() },
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        maxItemsInEachRow = if (large) 1 else Int.MAX_VALUE,
    ) {
        Text(labels.first, Modifier.align(Alignment.CenterVertically), fontWeight = FontWeight.Bold,
            style = MaterialTheme.typography.titleLarge)
        Text(caption, Modifier.align(Alignment.CenterVertically), color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium)
        ages.forEach { child ->
            Text(child.caption, Modifier.align(Alignment.CenterVertically), color = MaterialTheme.colorScheme.primary,
                style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
        }
    }
}

@Composable
internal fun AlbumGridRow(
    api: YearlyApi,
    row: List<Memory>,
    columns: Int,
    anchorID: Int?,
    open: (Memory) -> Unit,
    onPin: ((Memory) -> Unit)? = null,
    pinEnabled: Boolean = true,
) {
    val colors = MaterialTheme.colorScheme
    val shape = RoundedCornerShape(4.dp)
    Row(Modifier.fillMaxWidth().padding(horizontal = 5.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        row.forEach { item ->
            val focused = item.kind == "media" && item.id == anchorID
            val unread = item.raw.optBoolean("unread")
            Box(
                Modifier.weight(1f).clip(shape).then(if (focused) Modifier.border(3.dp, colors.primary, shape) else Modifier)
                    .clickable(role = Role.Button) { open(item) }
                    .semantics { if (unread) stateDescription = "未读" },
            ) {
                TimelineCard(api, item, selected = false, byUpload = false, details = false, showFavorite = onPin == null)
                if (onPin != null) {
                    val pinned = item.raw.optBoolean("is_pinned")
                    IconButton({ onPin(item) }, Modifier.align(Alignment.BottomStart), enabled = pinEnabled) {
                        Icon(if (pinned) Icons.Filled.PushPin else Icons.Outlined.PushPin,
                            if (pinned) "取消置顶" else "置顶",
                            Modifier.background(if (pinned) colors.primary else Color.Black.copy(alpha = .54f), CircleShape)
                                .padding(6.dp).size(18.dp),
                            tint = if (pinned) colors.onPrimary else Color.White)
                    }
                }
                if (focused) {
                    Icon(Icons.Outlined.MyLocation, "当前影像", Modifier.align(Alignment.TopStart)
                        .padding(5.dp).background(colors.primary, CircleShape).padding(4.dp).size(16.dp), tint = colors.onPrimary)
                }
                if (unread) {
                    Spacer(Modifier.align(Alignment.TopStart).padding(6.dp).size(12.dp)
                        .background(colors.primary, CircleShape).border(2.dp, colors.background, CircleShape))
                }
            }
        }
        repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
    }
}

internal data class AlbumGroup(val key: String, val day: String, val items: List<Memory>) {
    val total: Int get() = items.lastOrNull()?.raw?.optionalInt("upload_batch_total") ?: items.size
}

internal fun albumGroups(rows: List<Memory>, inbox: Boolean, recent: Boolean, favorites: Boolean = false): List<AlbumGroup> {
    if (favorites) {
        val (pinned, remaining) = rows.partition { it.raw.optBoolean("is_pinned") }
        return buildList {
            if (pinned.isNotEmpty()) add(AlbumGroup("pinned", "", pinned))
            addAll(albumGroups(remaining, inbox = false, recent = false))
        }
    }
    if (!inbox) return rows.groupBy { if (recent) it.uploadedDay else it.day }
        .map { (day, items) -> AlbumGroup(day, day, items) }
    val groups = mutableListOf<MutableList<Memory>>()
    for (item in rows) {
        val group = groups.lastOrNull()
        val first = group?.first()
        val owner = first?.raw?.optionalInt("owner_id")
        val date = first?.uploadedAt
        val batch = item.raw.text("upload_batch_id")
        if (batch.isNotEmpty() && group != null && first?.raw?.text("upload_batch_id") == batch) {
            group.add(item)
            continue
        }
        if (group != null && first != null && batch.isEmpty() && first.raw.text("upload_batch_id").isEmpty() &&
            owner != null && owner == item.raw.optionalInt("owner_id") &&
            first.raw.text("batch_name") == item.raw.text("batch_name") && date != null && item.uploadedAt != null &&
            first.uploadedDay == item.uploadedDay &&
            Duration.between(date, item.uploadedAt).abs() <= Duration.ofMinutes(10)
        ) group.add(item) else groups.add(mutableListOf(item))
    }
    return groups.map { AlbumGroup(it.first().key, it.first().uploadedDay, it) }
}

@Composable
internal fun AlbumShortcut(title: String, active: Boolean = false, railOpen: Boolean? = null, onClick: () -> Unit) {
    val color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
    Box(Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp).clickable(role = Role.Button, onClick = onClick)
        .semantics { selected = active }.padding(horizontal = 10.dp), contentAlignment = Alignment.Center) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
                color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (railOpen != null) Icon(Icons.Outlined.DateRange, if (railOpen) "收起日期轴" else "显示日期轴",
                Modifier.size(15.dp), tint = color)
        }
        if (active) Spacer(Modifier.align(Alignment.BottomCenter).padding(bottom = 4.dp)
            .size(24.dp, 3.dp).background(color, CircleShape))
    }
}
