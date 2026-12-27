package family.yearly.app

import android.net.Uri
import android.os.SystemClock
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class VideoLoopTest {
    @Test
    fun replaysFromZeroUnlessPausedOrClosed() = runBlocking {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val clip = File.createTempFile("video-loop", ".mp4", context.cacheDir)
        try {
            instrumentation.context.assets.open("metadata-creation.mp4").use { input ->
                clip.outputStream().use { input.copyTo(it) }
            }
            withContext(Dispatchers.Main) {
                val player = ExoPlayer.Builder(context).build()
                val loop = VideoLoop(player)
                try {
                    player.setMediaItem(MediaItem.fromUri(Uri.fromFile(clip)), 750L)
                    player.prepare()
                    player.play()
                    waitUntil { player.playbackState == Player.STATE_ENDED }
                    val ended = SystemClock.elapsedRealtime()
                    waitUntil { player.isPlaying && player.currentPosition < 500L }
                    assertTrue(SystemClock.elapsedRealtime() - ended >= 900L)

                    waitUntil { player.playbackState == Player.STATE_ENDED }
                    player.pause()
                    delay(1_200)
                    assertEquals(Player.STATE_ENDED, player.playbackState)

                    player.seekTo(750L)
                    player.play()
                    waitUntil { player.playbackState == Player.STATE_ENDED }
                    loop.close()
                    delay(1_200)
                    assertEquals(Player.STATE_ENDED, player.playbackState)
                } finally {
                    loop.close()
                    player.release()
                }
            }
        } finally {
            clip.delete()
        }
    }

    private suspend fun waitUntil(ready: () -> Boolean) = withTimeout(5_000) {
        while (!ready()) delay(10)
    }
}
