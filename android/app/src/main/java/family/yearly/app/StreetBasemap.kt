package family.yearly.app

import android.view.MotionEvent
import android.widget.FrameLayout
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView

@Composable
internal fun StreetBasemap(latitude: Float, longitude: Float, zoom: Double, modifier: Modifier, ready: (Boolean) -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val dark = MaterialTheme.colorScheme.background.luminance() < .2f
    val style = if (dark) "fiord" else "liberty"
    val view = remember(context) {
        MapLibre.getInstance(context)
        MapView(context, MapLibreMapOptions.createFromAttributes(context)
            .textureMode(true).logoEnabled(false).attributionEnabled(false).compassEnabled(false))
    }
    var map by remember(view) { mutableStateOf<MapLibreMap?>(null) }
    var rendered by remember(view, style) { mutableStateOf(false) }

    DisposableEffect(view, lifecycle) {
        view.onCreate(null)
        view.getMapAsync {
            it.uiSettings.setAllGesturesEnabled(false)
            map = it
        }
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> view.onStart()
                Lifecycle.Event.ON_RESUME -> view.onResume()
                Lifecycle.Event.ON_PAUSE -> view.onPause()
                Lifecycle.Event.ON_STOP -> view.onStop()
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) view.onPause()
            if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) view.onStop()
            view.onDestroy()
        }
    }
    DisposableEffect(view, map, style) {
        val success = MapView.OnDidFinishRenderingMapListener { if (it) rendered = true }
        val failure = MapView.OnDidFailLoadingMapListener { rendered = false }
        view.addOnDidFinishRenderingMapListener(success)
        view.addOnDidFailLoadingMapListener(failure)
        map?.setStyle("https://tiles.openfreemap.org/styles/$style")
        onDispose {
            view.removeOnDidFinishRenderingMapListener(success)
            view.removeOnDidFailLoadingMapListener(failure)
        }
    }
    val camera = CameraPosition.Builder().target(LatLng(latitude.toDouble(), longitude.toDouble()))
        .zoom(zoom).tilt(0.0).bearing(0.0).build()
    val streetRendered = rendered
    SideEffect {
        if (map?.cameraPosition != camera) map?.moveCamera(CameraUpdateFactory.newCameraPosition(camera))
        ready(streetRendered)
    }
    AndroidView(
        factory = {
            object : FrameLayout(it) {
                override fun dispatchTouchEvent(event: MotionEvent): Boolean = false
            }.apply {
                addView(view, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
            }
        },
        modifier = modifier.graphicsLayer { alpha = if (streetRendered) 1f else 0f }.clearAndSetSemantics {},
    )
}
