package family.yearly.app

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.nestedscroll.*
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.view.WindowCompat
import kotlinx.coroutines.launch
import kotlin.math.*

private fun <T> motionSpring() = spring<T>(dampingRatio = .84f, stiffness = 500f)
class MotionBackdrop {
    val sheets = mutableStateMapOf<Any, Float>()
    val progress: Float get() = sheets.values.maxOrNull() ?: 0f
}
val LocalMotionBackdrop = staticCompositionLocalOf { MotionBackdrop() }

enum class AlbumTab(val title: String) {
    ALBUM("相册"), UPDATES("动态"), UPLOAD("上传"), FAMILY("家人"), ACCOUNT("我的")
}

@Composable
fun AlbumNavigation(
    selected: AlbumTab,
    readOnly: Boolean,
    unread: Int,
    alert: UploadBatchAlert?,
    dismissAlert: () -> Unit,
    openAlert: (UploadBatchAlert) -> Unit,
    select: (AlbumTab) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val tabs = AlbumTab.entries.filter { it != AlbumTab.UPLOAD || !readOnly }
    Surface(color = colors.background) {
        Column {
            if (alert != null && unread > 0) {
                Surface(color = colors.primary, contentColor = colors.onPrimary) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.weight(1f).heightIn(min = 48.dp)
                            .clickable(role = Role.Button) { openAlert(alert) }
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Icon(Icons.Outlined.Notifications, null)
                            Text(alert.caption + "，点按查看", style = MaterialTheme.typography.bodyLarge)
                        }
                        IconButton(onClick = dismissAlert) { Icon(Icons.Outlined.Close, "收起这次提醒") }
                    }
                }
            }
            HorizontalDivider(color = colors.outlineVariant.copy(alpha = .55f))
            Row(Modifier.navigationBarsPadding().fillMaxWidth().selectableGroup(), verticalAlignment = Alignment.CenterVertically) {
                tabs.forEach { tab ->
                    val active = selected == tab
                    val upload = tab == AlbumTab.UPLOAD
                    val count = if (tab == AlbumTab.UPDATES) unread else 0
                    val icon = when (tab) {
                        AlbumTab.ALBUM -> Icons.Outlined.PhotoLibrary
                        AlbumTab.UPDATES -> Icons.Outlined.Notifications
                        AlbumTab.UPLOAD -> Icons.Outlined.Add
                        AlbumTab.FAMILY -> Icons.Outlined.People
                        AlbumTab.ACCOUNT -> Icons.Outlined.AccountCircle
                    }
                    val tint by animateColorAsState(
                        if (active) colors.primary else colors.onSurfaceVariant, tween(140), label = "tab"
                    )
                    Column(
                        Modifier.weight(1f).heightIn(min = 62.dp)
                            .selectable(active, role = Role.Tab) { select(tab) }
                            .semantics { if (count > 0) stateDescription = "${count} 项未读" }
                            .padding(vertical = 6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center,
                    ) {
                        BadgedBox(badge = {
                            if (count > 0) Badge(Modifier.clearAndSetSemantics {}) {
                                Text(if (count > 99) "99+" else count.toString())
                            }
                        }) {
                            Box(
                                Modifier.size(40.dp, 28.dp).then(
                                    if (upload) Modifier.background(colors.primary, RoundedCornerShape(10.dp)) else Modifier
                                ), contentAlignment = Alignment.Center,
                            ) {
                                Icon(icon, null, Modifier.size(24.dp), tint = if (upload) colors.onPrimary else tint)
                            }
                        }
                        Spacer(Modifier.height(2.dp))
                        Text(tab.title, color = tint, style = MaterialTheme.typography.labelMedium,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun MotionSegmentPages(titles: List<String>, modifier: Modifier = Modifier, content: @Composable (Int) -> Unit) {
    val pager = rememberPagerState(pageCount = { titles.size })
    val scope = rememberCoroutineScope()
    val position = pager.currentPage + pager.currentPageOffsetFraction
    val color = MaterialTheme.colorScheme.primary
    Column(modifier) {
        Box {
            Row(Modifier.fillMaxWidth()) {
                titles.forEachIndexed { index, title ->
                    val emphasis = (1 - abs(position - index)).coerceIn(0f, 1f)
                    TextButton({ scope.launch { pager.animateScrollToPage(index, animationSpec = motionSpring()) } }, Modifier.weight(1f)
                        .semantics { selected = pager.settledPage == index }) {
                        Text(title, color = lerp(MaterialTheme.colorScheme.onSurfaceVariant, color, emphasis),
                            fontWeight = FontWeight((400 + emphasis * 250).roundToInt()))
                    }
                }
            }
            Canvas(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(3.dp)) {
                val base = floor(position); val fraction = position - base; val width = size.width / titles.size
                val start = (base + fraction * fraction) * width + 10.dp.toPx()
                val end = (base + 2 - (1 - fraction).pow(2)) * width - 10.dp.toPx()
                drawRoundRect(color, Offset(start, 0f), Size(max(0f, end - start), size.height), CornerRadius(size.height))
            }
        }
        HorizontalPager(pager, Modifier.fillMaxWidth().weight(1f), verticalAlignment = Alignment.Top) { page -> content(page) }
    }
}

@Composable
fun MotionBottomSheet(onDismissRequest: () -> Unit, dismissible: Boolean = true, content: @Composable ColumnScope.(dismiss: (() -> Unit) -> Unit) -> Unit) {
    val scope = rememberCoroutineScope()
    val backdrop = LocalMotionBackdrop.current
    val token = remember { Any() }
    val offset = remember { Animatable(3000f) }
    var height by remember { mutableFloatStateOf(0f) }
    var closing by remember { mutableStateOf(false) }
    fun close(after: () -> Unit = {}) {
        if (closing) return
        closing = true
        scope.launch { offset.animateTo(height, motionSpring()); onDismissRequest(); after() }
    }
    fun settle(velocity: Float) {
        if (dismissible && (offset.value > height / 3 || (offset.value > 12 && velocity > 800))) close()
        else scope.launch { offset.animateTo(0f, motionSpring()) }
    }
    val progress = if (height > 0) (1 - offset.value / height).coerceIn(0f, 1f) else 0f
    SideEffect { backdrop.sheets[token] = progress }
    DisposableEffect(Unit) { onDispose { backdrop.sheets.remove(token) } }
    LaunchedEffect(height > 0) { if (height > 0) { offset.snapTo(height); offset.animateTo(0f, motionSpring()) } }
    val nested = remember(dismissible, height) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.Drag && offset.value > 0 && available.y < 0) {
                    val delta = max(available.y, -offset.value)
                    scope.launch { offset.snapTo(offset.value + delta) }; return Offset(0f, delta)
                }
                return Offset.Zero
            }
            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (dismissible && source == NestedScrollSource.Drag && available.y > 0) {
                    scope.launch { offset.snapTo(offset.value + available.y) }; return Offset(0f, available.y)
                }
                return Offset.Zero
            }
            override suspend fun onPreFling(available: Velocity): Velocity {
                if (offset.value > 0) { settle(available.y); return available }
                return Velocity.Zero
            }
        }
    }
    Dialog(onDismissRequest = { if (dismissible) close() }, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false, dismissOnBackPress = dismissible)) {
        val dialogWindow = (LocalView.current.parent as? DialogWindowProvider)?.window
        val lightBars = MaterialTheme.colorScheme.background.luminance() > .5f
        SideEffect {
            dialogWindow?.let { window ->
                window.setDimAmount(0f)
                WindowCompat.getInsetsController(window, window.decorView).apply {
                    isAppearanceLightStatusBars = lightBars
                    isAppearanceLightNavigationBars = lightBars
                }
            }
        }
        BoxWithConstraints(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = .26f * progress)).clickable(enabled = dismissible, onClick = { close() }))
            Surface(Modifier.align(Alignment.BottomCenter).fillMaxWidth().heightIn(max = maxHeight - 48.dp)
                .onSizeChanged { height = it.height.toFloat() }
                .graphicsLayer { translationY = offset.value }
                .nestedScroll(nested), shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp), color = MaterialTheme.colorScheme.surface) {
                Column(Modifier.navigationBarsPadding().imePadding()) {
                    Box(Modifier.fillMaxWidth().height(28.dp).draggable(
                        state = rememberDraggableState { delta -> if (dismissible) scope.launch { offset.snapTo(max(-30f, offset.value + if (offset.value < 0) delta * .15f else delta)) } },
                        orientation = Orientation.Vertical, onDragStopped = { settle(it) }), contentAlignment = Alignment.Center) {
                        Box(Modifier.size(36.dp, 4.dp).clip(RoundedCornerShape(2.dp)).background(MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .4f)))
                    }
                    content { after -> close(after) }
                }
            }
        }
    }
}
