package family.yearly.app

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.IOException
import java.security.MessageDigest
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidUpdateTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test
    fun comparesThePublishedVersionCodeInsteadOfTheDisplayName() = runBlocking {
        val sha = "a".repeat(64)
        val client = server("""{"versionCode":26121001,"versionName":"1.2.3","size":100,"sha256":"$sha"}""")
        assertEquals(AndroidRelease(26121001, "1.2.3", AndroidUpdateFile(100, sha), emptyMap()), checkAndroidUpdate(client, 26120902))
        assertNull(checkAndroidUpdate(client, 26121001))
        assertNull(checkAndroidUpdate(client, 26121002))
    }

    @Test
    fun downloadsOnlyThePatchForTheExactInstalledApk() = runBlocking {
        verifyDownload(validPatch = true)
    }

    @Test
    fun downloadsTheFullApkIfThePatchCannotBeApplied() = runBlocking {
        verifyDownload(validPatch = false)
    }

    private suspend fun verifyDownload(validPatch: Boolean) {
        val base = ByteArray(128) { it.toByte() }
        val target = base + byteArrayOf(8, 9, 10)
        val patch = ByteArrayOutputStream().apply {
            DataOutputStream(this).use { instructions ->
                instructions.writeInt(0x59415031)
                instructions.writeByte('C'.code)
                instructions.writeInt(if (validPatch) 0 else 1)
                instructions.writeInt(base.size)
                instructions.writeByte('L'.code)
                instructions.writeInt(3)
                instructions.write(target, base.size, 3)
            }
        }.toByteArray()
        val baseDigest = fileInfo(base).sha256
        val release = AndroidRelease(26121003, "1.2.5", fileInfo(target), mapOf(baseDigest to fileInfo(patch)))
        val requested = mutableListOf<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            val asset = request.url.pathSegments.last()
            requested += asset
            val bytes = when (asset) {
                "$baseDigest.patch" -> patch
                "latest.apk" -> target
                else -> error("Unrecognized asset $asset")
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200)
                .message("Test response").body(bytes.toResponseBody()).build()
        }.build()
        val original = temporary.newFile("installed.apk").apply { writeBytes(base) }
        val directory = temporary.newFolder("updates")
        val result = downloadAndroidUpdate(client, release, original, directory,
            { assertArrayEquals(target, it.readBytes()) }) { _, _ -> }
        assertArrayEquals(target, result.readBytes())
        assertEquals(if (validPatch) listOf("$baseDigest.patch") else listOf("$baseDigest.patch", "latest.apk"), requested)
        assertEquals(listOf(result), directory.listFiles()?.toList())
    }

    private fun fileInfo(bytes: ByteArray) = AndroidUpdateFile(
        bytes.size,
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xff) },
    )

    @Test
    fun missingOrInvalidMetadataIsAnErrorRatherThanAnUpToDateResult() {
        assertThrows(IOException::class.java) {
            runBlocking { checkAndroidUpdate(server("Unavailable", code = 503), 26120902) }
        }
        assertThrows(IllegalArgumentException::class.java) {
            runBlocking { checkAndroidUpdate(server("""{"versionCode":1.5,"versionName":"1.2.3"}"""), 26120902) }
        }
    }

    private fun server(body: String, code: Int = 200) = OkHttpClient.Builder()
        .addInterceptor { chain ->
            val request = chain.request()
            assertEquals("https://refblogs.com/yearly/download/android/latest.json", request.url.toString())
            assertNull(request.header("Authorization"))
            assertNull(request.header("Cookie"))
            Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_1_1)
                .code(code)
                .message("Test response")
                .body(body.toResponseBody())
                .build()
        }
        .build()
}
