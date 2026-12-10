package family.yearly.app

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.CacheControl
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject

private const val RELEASE_BASE_URL = "https://refblogs.com/yearly/download/android/"
private val releaseVersionName = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")

internal data class AndroidRelease(val versionCode: Int, val versionName: String)

internal suspend fun checkAndroidUpdate(client: OkHttpClient, installedVersion: Int): AndroidRelease? =
    withContext(Dispatchers.IO) {
        val request = Request.Builder()
            .url("${RELEASE_BASE_URL}latest.json")
            .cacheControl(CacheControl.FORCE_NETWORK)
            .build()
        val updateClient = client.newBuilder().callTimeout(10, TimeUnit.SECONDS).build()
        updateClient.newCall(request).execute().use { response ->
            val body = response.body
            if (!response.isSuccessful || body == null) throw IOException("Cannot read Android release")
            val manifest = JSONObject(body.string())
            val code = manifest.get("versionCode")
            val name = manifest.getString("versionName")
            require(code is Int && code > 0 && name.matches(releaseVersionName))
            if (code > installedVersion) AndroidRelease(code, name) else null
        }
    }

@Composable
internal fun AndroidUpdateButton(client: OkHttpClient) {
    val scope = rememberCoroutineScope()
    val uri = LocalUriHandler.current
    var checking by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var release by remember { mutableStateOf<AndroidRelease?>(null) }

    OutlinedButton(
        onClick = {
            checking = true
            message = ""
            scope.launch {
                try {
                    release = checkAndroidUpdate(client, BuildConfig.VERSION_CODE)
                    if (release == null) message = "已是最新版本"
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    message = "暂时无法检查更新，请稍后重试。"
                } finally {
                    checking = false
                }
            }
        },
        enabled = !checking,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
    ) {
        Text(if (checking) "正在检查更新…" else "版本更新")
    }

    if (message.isNotEmpty()) {
        Text(
            message,
            Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }

    release?.let { latest ->
        ConfirmDialog(
            title = "发现新版本",
            message = "Yearly Android ${latest.versionName} (${latest.versionCode})。下载后请按系统提示安装。",
            confirm = "下载更新",
            close = { release = null },
        ) {
            release = null
            try {
                uri.openUri("${RELEASE_BASE_URL}latest.apk")
            } catch (_: IllegalArgumentException) {
                message = "无法打开下载链接，请稍后重试。"
            }
        }
    }
}
