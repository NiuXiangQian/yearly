package family.yearly.app

import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.security.MessageDigest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

internal const val ANDROID_RELEASE_BASE = "https://refblogs.com/yearly/download/android/"
internal const val ANDROID_UPDATE_DIRECTORY = "android-updates"

internal data class AndroidUpdateFile(val size: Int, val sha256: String)

internal data class AndroidRelease(
    val versionCode: Int,
    val versionName: String,
    val apk: AndroidUpdateFile,
    val patches: Map<String, AndroidUpdateFile>,
) {
    val url = "${ANDROID_RELEASE_BASE}releases/$versionCode-$versionName-${apk.sha256}/"
}

internal enum class AndroidUpdateStage { PATCH, APPLYING, APK }

internal suspend fun downloadAndroidUpdate(
    client: OkHttpClient,
    release: AndroidRelease,
    installedApk: File?,
    directory: File,
    validateApk: (File) -> Unit,
    progress: suspend (AndroidUpdateStage, Int) -> Unit,
): File = withContext(Dispatchers.IO) {
    if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Cannot prepare update directory")
    val apk = File(directory, "Yearly-${release.versionCode}.apk")
    val partial = File.createTempFile("update-", ".apk", directory)
    try {
        // Reuse the verified download if the installer was closed or permission was denied.
        if (apk.isFile && apk.length() == release.apk.size.toLong() && fileSha256(apk) == release.apk.sha256) {
            validateApk(apk)
            return@withContext apk
        }
        val patched = if (installedApk != null && release.patches.isNotEmpty()) {
            try {
                val base = fileSha256(installedApk)
                val patch = release.patches[base]
                if (patch == null) {
                    false
                } else {
                    val patchFile = File.createTempFile("patch-", ".part", directory)
                    try {
                        downloadUpdateFile(client, release.url + "$base.patch", patch, patchFile) { percent ->
                            progress(AndroidUpdateStage.PATCH, percent)
                        }
                        progress(AndroidUpdateStage.APPLYING, 0)
                        applyAndroidPatch(installedApk, patchFile, partial, release.apk.size)
                        if (fileSha256(partial) != release.apk.sha256) throw IOException("Rebuilt APK checksum differs")
                        validateApk(partial)
                        true
                    } finally {
                        patchFile.delete()
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: IOException) {
                false
            } catch (_: SecurityException) {
                false
            }
        } else false
        if (!patched) {
            downloadUpdateFile(client, release.url + "latest.apk", release.apk, partial) { percent ->
                progress(AndroidUpdateStage.APK, percent)
            }
            validateApk(partial)
        }
        if (!partial.renameTo(apk)) throw IOException("Cannot save update")
        directory.listFiles()?.forEach { previous ->
            val version = previous.name.removePrefix("Yearly-").removeSuffix(".apk").toIntOrNull()
            if (version != null && version < release.versionCode) previous.delete()
        }
        apk
    } finally {
        partial.delete()
    }
}

private suspend fun downloadUpdateFile(
    client: OkHttpClient,
    url: String,
    expected: AndroidUpdateFile,
    destination: File,
    progress: suspend (Int) -> Unit,
) {
    progress(0)
    val request = Request.Builder().url(url).build()
    client.newCall(request).execute().use { response ->
        val body = response.body
        if (!response.isSuccessful || body == null) throw IOException("Cannot download update")
        val length = body.contentLength()
        if (length >= 0 && length != expected.size.toLong()) throw IOException("Incorrect update length")
        body.byteStream().use { input ->
            destination.outputStream().buffered().use { output ->
                val digest = MessageDigest.getInstance("SHA-256")
                val buffer = ByteArray(64 * 1024)
                var received = 0L
                var previous = 0
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val count = input.read(buffer)
                    if (count < 0) break
                    received += count
                    if (received > expected.size) throw IOException("Update exceeds expected length")
                    digest.update(buffer, 0, count)
                    output.write(buffer, 0, count)
                    val percent = (received * 100 / expected.size).toInt()
                    if (percent != previous) {
                        previous = percent
                        progress(percent)
                    }
                }
                if (received != expected.size.toLong() || digest.digest().hex() != expected.sha256) {
                    throw IOException("Update checksum differs")
                }
            }
        }
    }
}

private suspend fun fileSha256(file: File) = file.inputStream().buffered().use { input ->
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(64 * 1024)
    while (true) {
        currentCoroutineContext().ensureActive()
        val count = input.read(buffer)
        if (count < 0) break
        digest.update(buffer, 0, count)
    }
    digest.digest().hex()
}

private fun ByteArray.hex() = joinToString("") { "%02x".format(it.toInt() and 0xff) }

internal suspend fun applyAndroidPatch(base: File, patch: File, target: File, targetSize: Int) {
    DataInputStream(patch.inputStream().buffered()).use { input ->
        if (input.readInt() != 0x59415031) throw IOException("Unsupported APK patch")
        RandomAccessFile(base, "r").use { original ->
            target.outputStream().buffered().use { output ->
                val buffer = ByteArray(64 * 1024)
                var remaining = targetSize
                while (remaining > 0) {
                    val operation = input.readUnsignedByte().toChar()
                    val offset = when (operation) {
                        'C' -> input.readInt().toLong()
                        'L' -> 0L
                        else -> throw IOException("Unknown APK patch operation")
                    }
                    val size = input.readInt()
                    if (size <= 0 || size > remaining || offset < 0 ||
                        (operation == 'C' && offset + size > original.length())
                    ) throw IOException("Invalid APK patch range")
                    if (operation == 'C') original.seek(offset)
                    var unread = size
                    while (unread > 0) {
                        currentCoroutineContext().ensureActive()
                        val count = minOf(unread, buffer.size)
                        if (operation == 'C') original.readFully(buffer, 0, count)
                        else input.readFully(buffer, 0, count)
                        output.write(buffer, 0, count)
                        unread -= count
                    }
                    remaining -= size
                }
                if (input.read() != -1) throw IOException("Unexpected bytes after APK patch")
            }
        }
    }
}
