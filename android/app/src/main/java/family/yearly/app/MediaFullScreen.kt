package family.yearly.app

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Fullscreen
import androidx.compose.material.icons.outlined.FullscreenExit
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat

@Composable
internal fun EnterMediaFullScreen(enter: () -> Unit) {
    IconButton(enter) { Icon(Icons.Outlined.Fullscreen, "全屏") }
}

// Keep the player and pager mounted. Only the window hosting this preview owns its bars.
@Composable
internal fun ExitMediaFullScreen(exit: () -> Unit) {
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window
        ?: (LocalContext.current as Activity).window
    DisposableEffect(window) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        val behavior = controller.systemBarsBehavior
        val insets = ViewCompat.getRootWindowInsets(window.decorView)
        val status = WindowInsetsCompat.Type.statusBars()
        val navigation = WindowInsetsCompat.Type.navigationBars()
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(status or navigation)
        onDispose {
            controller.systemBarsBehavior = behavior
            if (insets?.isVisible(status) != false) controller.show(status)
            if (insets?.isVisible(navigation) != false) controller.show(navigation)
        }
    }
    BackHandler(onBack = exit)
    Box(Modifier.fillMaxSize().displayCutoutPadding().padding(top = 6.dp, end = 12.dp),
        contentAlignment = Alignment.TopEnd) {
        IconButton(exit) {
            Icon(Icons.Outlined.FullscreenExit, "退出全屏",
                Modifier.background(Color.Black.copy(alpha = .55f), CircleShape).padding(6.dp), tint = Color.White)
        }
    }
}
