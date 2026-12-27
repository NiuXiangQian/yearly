package family.yearly.app

import android.os.Handler
import androidx.media3.common.Player

internal class VideoLoop(private val player: Player) : Player.Listener, AutoCloseable {
    private val handler = Handler(player.applicationLooper)
    private val replay = Runnable {
        // Keep playWhenReady under the control of the user and the screen lifecycle.
        if (player.playbackState == Player.STATE_ENDED && player.playWhenReady) player.seekTo(0L)
    }

    init {
        player.addListener(this)
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        handler.removeCallbacks(replay)
        if (playbackState == Player.STATE_ENDED && player.playWhenReady) {
            handler.postDelayed(replay, 1_000L)
        }
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        if (!playWhenReady) handler.removeCallbacks(replay)
    }

    override fun close() {
        handler.removeCallbacks(replay)
        player.removeListener(this)
    }
}
