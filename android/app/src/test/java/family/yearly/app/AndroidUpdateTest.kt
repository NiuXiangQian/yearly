package family.yearly.app

import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class AndroidUpdateTest {
    @Test
    fun comparesThePublishedVersionCodeInsteadOfTheDisplayName() = runBlocking {
        val client = server("""{"versionCode":26121001,"versionName":"1.2.3"}""")
        assertEquals(AndroidRelease(26121001, "1.2.3"), checkAndroidUpdate(client, 26120902))
        assertNull(checkAndroidUpdate(client, 26121001))
        assertNull(checkAndroidUpdate(client, 26121002))
    }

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
