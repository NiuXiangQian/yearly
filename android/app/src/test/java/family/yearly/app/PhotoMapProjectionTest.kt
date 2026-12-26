package family.yearly.app

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PhotoMapProjectionTest {
    private val lat = 39.8646354
    private val lon = 116.4339348

    @Test fun capturePreviewAndPhotoMapUseTheSameWgs84Center() {
        val photo = PhotoMapGroup(JSONObject().put("id", "capture").put("count", 1)
            .put("latitude", lat).put("longitude", lon))
        val bounds = MapBounds.read(JSONObject().put("south", lat).put("north", lat)
            .put("west", lon).put("east", lon))
        val camera = MapCamera.fit(bounds, .7f)
        assertEquals(lat, camera.latitude, 1e-10)
        assertEquals(lon, camera.longitude, 1e-10)
        val pin = camera.project(photo.latitude, photo.longitude, 1200f, 840f)
        assertEquals(600f, pin.x, .001f)
        assertEquals(420f, pin.y, .001f)
    }

    @Test fun closeEastAndWestPinsStayDistinctAtStreetZoom() {
        val camera = MapCamera(lat, lon, .022)
        val west = camera.project(lat, lon - .00002, 1100f, 800f)
        val east = camera.project(lat, lon + .00002, 1100f, 800f)
        assertEquals(549f, west.x, .001f)
        assertEquals(551f, east.x, .001f)
        val bounds = camera.bounds(800f / 1100f)
        assertEquals(lon - .011, bounds.west, 1e-10)
        assertEquals(lon + .011, bounds.east, 1e-10)
    }

    @Test fun wrappedViewportKeepsBothSidesOfTheDateLine() {
        val camera = MapCamera.fit(MapBounds(0.0, 179.99, 0.0, -179.99), 1f)
        val viewport = camera.bounds(1f)
        assertTrue(viewport.west > viewport.east)
        val west = camera.project(0.0, 179.99, 700f, 700f)
        val east = camera.project(0.0, -179.99, 700f, 700f)
        assertEquals(150f, west.x, .001f)
        assertEquals(550f, east.x, .001f)
        assertEquals(360.0, MapCamera().bounds(1f).longitudeSpan, 0.0)
    }
}
