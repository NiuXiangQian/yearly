package family.yearly.app

import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ChevronLeft
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@OptIn(ExperimentalFoundationApi::class)
@Suppress("DEPRECATION")
@Composable
internal fun UploadTaskPreview(
    api: YearlyApi, queue: UploadQueue, entries: List<UploadItem>, initialId: String, dismiss: () -> Unit,
) {
    val pager = rememberPagerState(initialPage = entries.indexOfFirst { it.id == initialId }.coerceAtLeast(0)) { entries.size }
    val scope = rememberCoroutineScope()
    var zoomed by remember { mutableStateOf(false) }
    var resetZoom by remember { mutableIntStateOf(0) }
    var fullScreen by remember { mutableStateOf(false) }
    Dialog({ if (fullScreen) fullScreen = false else dismiss() },
        DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        SideEffect {
            window?.let {
                it.statusBarColor = android.graphics.Color.BLACK
                it.navigationBarColor = android.graphics.Color.BLACK
                WindowCompat.getInsetsController(it, it.decorView).apply {
                    isAppearanceLightStatusBars = false
                    isAppearanceLightNavigationBars = false
                }
            }
        }
        Surface(Modifier.fillMaxSize(), color = Color.Black, contentColor = Color.White) {
            Column(Modifier.fillMaxSize().then(if (fullScreen) Modifier else Modifier.safeDrawingPadding())) {
                if (!fullScreen) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(dismiss) { Icon(Icons.Outlined.Close, "关闭预览") }
                    Text(entries.getOrElse(pager.currentPage) { entries.last() }.name, Modifier.weight(1f),
                        textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    EnterMediaFullScreen { fullScreen = true }
                }
                HorizontalPager(pager, Modifier.weight(1f).fillMaxWidth(), userScrollEnabled = !zoomed,
                    key = { entries[it].id }) { index ->
                    val active = pager.settledPage == index
                    UploadPreviewMedia(api, queue, entries[index], active, resetZoom,
                        onPhotoTap = { fullScreen = !fullScreen }) { if (active) zoomed = it }
                }
                if (!fullScreen && zoomed) TextButton({ resetZoom++; zoomed = false }, Modifier.align(Alignment.CenterHorizontally),
                    colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) { Text("恢复大小") }
                if (!fullScreen && entries.size > 1) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage - 1) } },
                            enabled = !zoomed && pager.currentPage > 0) { Icon(Icons.Outlined.ChevronLeft, "上一项影像") }
                        Text("${pager.currentPage + 1} / ${entries.size}", Modifier.weight(1f), textAlign = TextAlign.Center)
                        IconButton({ scope.launch { pager.animateScrollToPage(pager.currentPage + 1) } },
                            enabled = !zoomed && pager.currentPage < entries.lastIndex) { Icon(Icons.Outlined.ChevronRight, "下一项影像") }
                    }
                }
            }
            if (fullScreen) ExitMediaFullScreen { fullScreen = false }
        }
    }
}

private sealed interface UploadPreviewSource {
    data class Local(val uri: Uri, val video: Boolean) : UploadPreviewSource
    data class Archived(val memory: Memory) : UploadPreviewSource
    data object Unavailable : UploadPreviewSource
}

@Composable
private fun UploadPreviewMedia(
    api: YearlyApi, queue: UploadQueue, entry: UploadItem, active: Boolean, resetZoom: Int,
    onPhotoTap: () -> Unit, onZoom: (Boolean) -> Unit,
) {
    val context = LocalContext.current
    var attempt by remember(entry.id) { mutableIntStateOf(0) }
    var failed by remember(entry.id, active, attempt) { mutableStateOf(false) }
    val original = queue.cachedOriginal(entry)
    val motion = queue.cachedOriginal(entry, "live_video")
    val archivedId = entry.mediaId.takeIf { entry.phase in listOf("complete", "skipped") }
    val source by produceState<UploadPreviewSource?>(null, entry.id, archivedId, entry.terminal, original, motion, active, attempt) {
        value = null
        if (!active) return@produceState
        val local = withContext(Dispatchers.IO) {
            when {
                motion?.isFile == true -> UploadPreviewSource.Local(Uri.fromFile(motion), true)
                original?.isFile == true -> UploadPreviewSource.Local(Uri.fromFile(original), entry.type == "video")
                entry.terminal -> null
                else -> {
                    val uri = Uri.parse(entry.source).takeIf { it.scheme == "content" }
                    if (uri != null && runCatching { context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { true } == true }.getOrDefault(false)) {
                        UploadPreviewSource.Local(uri, entry.type == "video")
                    } else null
                }
            }
        }
        val archived = if (local == null && archivedId != null) {
            try {
                UploadPreviewSource.Archived(Memory(api.getObject("/media/$archivedId")))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
        } else null
        value = local ?: archived ?: UploadPreviewSource.Unavailable
    }
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (active) {
            val current = source
            when {
                failed || current == UploadPreviewSource.Unavailable -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("预览暂不可用")
                    TextButton({ attempt++ }, colors = ButtonDefaults.textButtonColors(contentColor = Color.White)) { Text("重试预览") }
                }
                current is UploadPreviewSource.Archived -> MediaCanvas(api, current.memory, true, maxHeight, resetZoom,
                    onPhotoTap = onPhotoTap, onZoom = onZoom)
                current is UploadPreviewSource.Local && current.video -> key(current.uri, attempt) {
                    NativePlayer(current.uri.toString(), rendered = true, onFirstFrame = {}, onEnd = {},
                        onError = { failed = true }, controls = true, loopVideo = entry.type == "video", autoPlay = false)
                }
                current is UploadPreviewSource.Local -> AsyncImage(current.uri, "照片预览", Modifier.fillMaxSize().clickable(onClick = onPhotoTap),
                    contentScale = ContentScale.Fit, onError = { failed = true })
                else -> CircularProgressIndicator(Modifier.size(26.dp), color = Color.White, strokeWidth = 2.dp)
            }
        }
    }
}
