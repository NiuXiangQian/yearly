package family.yearly.app

import android.content.ContentResolver
import android.content.ContentUris
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal const val AlbumSelectionLimit = 100

private data class AlbumItem(val uri: Uri, val name: String, val addedAt: Long, val video: Boolean)

@Composable
internal fun DeviceAlbumPicker(onDismiss: () -> Unit, onAdd: (List<Uri>) -> Unit) {
    val resolver = LocalContext.current.contentResolver
    var selection by rememberSaveable { mutableStateOf(arrayListOf<Uri>()) }
    var retry by rememberSaveable { mutableStateOf(0) }
    val album by produceState<Result<List<AlbumItem>>?>(null, resolver, retry) {
        value = null
        value = withContext(Dispatchers.IO) { runCatching { readDeviceAlbum(resolver) } }
    }
    val items = album?.getOrNull()
    val selected = selection.toSet()
    Dialog(onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize()) {
                PageBar("选择照片与视频", onDismiss)
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    when {
                        album == null -> CircularProgressIndicator()
                        items == null -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("无法读取相册")
                            TextButton({ retry++ }) { Text("重试") }
                        }
                        items.isEmpty() -> Text("相册里还没有照片或视频")
                        else -> LazyVerticalGrid(
                            columns = GridCells.Adaptive(94.dp),
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(8.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            items(items, key = { it.uri.toString() }) { item ->
                                val checked = item.uri in selected
                                AlbumThumbnail(item, checked, checked || selected.size < AlbumSelectionLimit) {
                                    selection = ArrayList(if (checked) selection - item.uri else selection + item.uri)
                                }
                            }
                        }
                    }
                }
                Surface(tonalElevation = 2.dp) {
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                        if (selection.size == AlbumSelectionLimit) {
                            Text("一次最多选择 $AlbumSelectionLimit 项", style = MaterialTheme.typography.labelMedium)
                        }
                        Button(
                            onClick = { onAdd(selection.toList()) },
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                            enabled = items != null && selection.isNotEmpty(),
                            shape = MaterialTheme.shapes.small,
                        ) { Text(if (selection.isEmpty()) "添加" else "添加 ${selection.size} 项") }
                    }
                }
            }
        }
    }
}

@Composable
private fun AlbumThumbnail(item: AlbumItem, checked: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val resolver = LocalContext.current.contentResolver
    val bitmap by produceState<Bitmap?>(null, resolver, item.uri) {
        value = withContext(Dispatchers.IO) { runCatching { loadAlbumThumbnail(resolver, item) }.getOrNull() }
    }
    val label = (if (item.video) "视频" else "照片") + " ${item.name}"
    Box(
        Modifier.aspectRatio(1f).clip(RoundedCornerShape(6.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .toggleable(checked, enabled = enabled, role = Role.Checkbox) { onClick() }
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) {
        val image = bitmap
        if (image != null) Image(image.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Icon(if (item.video) Icons.Outlined.PlayArrow else Icons.Outlined.Image, null)
        if (item.video) Icon(
            Icons.Outlined.PlayArrow, null,
            Modifier.align(Alignment.BottomStart).padding(4.dp).size(22.dp).background(Color.Black.copy(alpha = .75f), CircleShape),
            tint = Color.White,
        )
        Box(
            Modifier.align(Alignment.TopEnd).padding(6.dp).size(24.dp)
                .background(if (checked) MaterialTheme.colorScheme.primary else Color.Black.copy(alpha = .65f), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (checked) Icons.Outlined.Check else Icons.Outlined.RadioButtonUnchecked,
                null, Modifier.size(18.dp), tint = if (checked) MaterialTheme.colorScheme.onPrimary else Color.White,
            )
        }
    }
}

private fun readDeviceAlbum(resolver: ContentResolver): List<AlbumItem> = buildList {
    val images = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    val videos = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
    val projection = arrayOf(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATE_ADDED)
    for (collection in listOf(images, videos)) {
        checkNotNull(resolver.query(collection, projection, null, null, null)).use { cursor ->
            while (cursor.moveToNext()) {
                val uri = ContentUris.withAppendedId(collection, cursor.getLong(0))
                add(AlbumItem(uri, cursor.getString(1).orEmpty(), cursor.getLong(2), collection == videos))
            }
        }
    }
}.sortedByDescending { it.addedAt }

@Suppress("DEPRECATION")
private fun loadAlbumThumbnail(resolver: ContentResolver, item: AlbumItem): Bitmap? {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return resolver.loadThumbnail(item.uri, Size(256, 256), null)
    val id = ContentUris.parseId(item.uri)
    return if (item.video) MediaStore.Video.Thumbnails.getThumbnail(resolver, id, MediaStore.Video.Thumbnails.MINI_KIND, null)
    else MediaStore.Images.Thumbnails.getThumbnail(resolver, id, MediaStore.Images.Thumbnails.MINI_KIND, null)
}
