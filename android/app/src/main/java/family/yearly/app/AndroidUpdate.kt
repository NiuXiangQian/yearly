package family.yearly.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import java.io.File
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

private val releaseVersionName = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
private val releaseDigest = Regex("[0-9a-f]{64}")

internal suspend fun checkAndroidUpdate(client: OkHttpClient, installedVersion: Int): AndroidRelease? =
    withContext(Dispatchers.IO) {
        val request = Request.Builder()
            .url("${ANDROID_RELEASE_BASE}latest.json")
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
            if (code <= installedVersion) return@use null
            val apk = manifest.updateFile() ?: throw IOException("Invalid update checksum or length")
            val patches = manifest.optJSONObject("patches")
            val candidates = buildMap {
                if (patches != null) {
                    for (key in patches.keys()) {
                        val patch = patches.optJSONObject(key)?.updateFile()
                        if (key.matches(releaseDigest) && patch != null && patch.size < apk.size) put(key, patch)
                    }
                }
            }
            AndroidRelease(code, name, apk, candidates)
        }
    }

private fun JSONObject.updateFile(): AndroidUpdateFile? {
    val size = opt("size") as? Int ?: return null
    val hash = opt("sha256") as? String ?: return null
    return if (size > 0 && hash.matches(releaseDigest)) AndroidUpdateFile(size, hash) else null
}

@Suppress("DEPRECATION")
internal fun validateAndroidUpdate(context: Context, apk: File, versionCode: Int) {
    val manager = context.packageManager
    val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
    val downloaded = manager.getPackageArchiveInfo(apk.path, flags) ?: throw IOException("APK is not readable")
    if (downloaded.packageName != context.packageName || PackageInfoCompat.getLongVersionCode(downloaded) != versionCode.toLong()) {
        throw IOException("Incorrect update package or version")
    }
    fun signers(info: PackageInfo) =
        if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners.orEmpty().toSet()
        else info.signatures.orEmpty().toSet()
    val expected = signers(manager.getPackageInfo(context.packageName, flags))
    if (expected.isEmpty() || signers(downloaded) != expected) throw IOException("Incorrect update signing certificate")
}

@Composable
internal fun AndroidUpdateButton(client: OkHttpClient) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val updates = File(context.cacheDir, ANDROID_UPDATE_DIRECTORY)
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var readyVersion by rememberSaveable { mutableStateOf<Int?>(null) }
    val ready = readyVersion?.takeIf { it > BuildConfig.VERSION_CODE }
        ?.let { File(updates, "Yearly-$it.apk") }?.takeIf(File::isFile)

    fun openInstaller(apk: File) {
        try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", apk)
            context.startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            })
            message = "请在系统界面确认安装。"
        } catch (_: ActivityNotFoundException) {
            message = "无法打开系统安装界面。"
        } catch (_: SecurityException) {
            message = "系统未允许 Yearly 请求安装更新。"
        }
    }
    val installPermission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val apk = readyVersion?.let { File(updates, "Yearly-$it.apk") }
        if (context.packageManager.canRequestPackageInstalls() && apk?.isFile == true) {
            openInstaller(apk)
        } else {
            message = "请允许 Yearly 安装应用，再点「安装更新」。"
        }
    }
    fun requestInstall(apk: File) {
        if (context.packageManager.canRequestPackageInstalls()) {
            openInstaller(apk)
        } else {
            message = "首次更新请允许 Yearly 安装应用，返回后继续安装。"
            try {
                installPermission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}")))
            } catch (_: ActivityNotFoundException) {
                openInstaller(apk)
            }
        }
    }

    OutlinedButton(
        onClick = {
            if (ready != null) {
                requestInstall(ready)
            } else {
                busy = true
                message = "正在检查更新…"
                scope.launch {
                    try {
                        val release = checkAndroidUpdate(client, BuildConfig.VERSION_CODE)
                        if (release == null) {
                            message = "已是最新版本"
                        } else {
                            val installedApk = context.applicationInfo.takeIf { it.splitSourceDirs.isNullOrEmpty() }
                                ?.sourceDir?.let(::File)
                            val apk = downloadAndroidUpdate(client, release, installedApk, updates,
                                { validateAndroidUpdate(context, it, release.versionCode) }) { stage, percent ->
                                withContext(Dispatchers.Main.immediate) {
                                    message = when (stage) {
                                        AndroidUpdateStage.PATCH -> "正在下载增量包 · $percent%"
                                        AndroidUpdateStage.APPLYING -> "正在还原并校验更新包…"
                                        AndroidUpdateStage.APK -> "正在下载完整安装包 · $percent%"
                                    }
                                }
                            }
                            readyVersion = release.versionCode
                            requestInstall(apk)
                        }
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        message = "暂时无法完成更新，请稍后重试。"
                    } finally {
                        busy = false
                    }
                }
            }
        },
        enabled = !busy,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
    ) {
        Text(if (ready != null) "安装更新" else "版本更新")
    }

    if (message.isNotEmpty()) {
        Text(
            message,
            Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }

}
