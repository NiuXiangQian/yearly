import MapKit

@main
struct NativeMapProjectionTests {
    static func main() {
        let gps = NativeMapProjection.calibrationGPS
        let projection = NativeMapProjection.gcj02
        let display = projection.mapCoordinate(for: gps)
        precondition(display.longitude - gps.longitude > 0.006, "Beijing pins should move east")
        precondition(distance(display, NativeMapProjection.calibrationAmap) < 25, "Pin should align with the public station")
        precondition(distance(projection.gpsCoordinate(for: display), gps) < 0.01, "Projection round trip")
        precondition(distance(NativeMapProjection.wgs84.mapCoordinate(for: gps), gps) < 0.01, "WGS display")
        precondition(NativeMapProjection.calibrated(from: [gps]) == .wgs84)
        precondition(NativeMapProjection.calibrated(from: [NativeMapProjection.calibrationAmap]) == .gcj02)
        precondition(NativeMapProjection.calibrated(from: [gps, NativeMapProjection.calibrationAmap]) == nil)
        precondition(NativeMapProjection.calibrated(from: []) == nil)
        precondition(NativeMapProjection.fallback(region: "CN") == .gcj02)
        precondition(NativeMapProjection.fallback(region: "US") == .wgs84)

        for (latitude, longitude) in [(37.5665, 126.9780), (22.2819, 114.1584), (25.0330, 121.5654),
                                      (22.1987, 113.5439), (47.9188, 106.9176), (37.7726, -122.4602)] {
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            precondition(distance(projection.mapCoordinate(for: point), point) < 0.01, "Use the original point outside the conversion area")
            precondition(distance(projection.gpsCoordinate(for: point), point) < 0.01, "Preserve external viewport boundaries")
        }

        let single = NativeMapBounds(south: gps.latitude, west: gps.longitude, north: gps.latitude, east: gps.longitude)
        let camera = single.cameraRegion(padded: false, projection: projection)
        precondition(distance(camera.center, display) < 0.01, "Camera and marker use the same coordinates")

        let visible = NativeMapBounds(south: display.latitude - 0.001, west: display.longitude - 0.001,
                                      north: display.latitude + 0.001, east: display.longitude + 0.001)
        let query = visible.gpsBounds(using: projection)
        precondition(visible.west > gps.longitude && query.west < gps.longitude && query.east > gps.longitude)
        precondition(query.south < gps.latitude && query.north > gps.latitude)
        let edgeGPS = CLLocationCoordinate2D(latitude: gps.latitude, longitude: query.west + 0.0001)
        let edgeDisplay = projection.mapCoordinate(for: edgeGPS)
        precondition(edgeDisplay.longitude > visible.west && edgeDisplay.longitude < visible.east)
        let wrapped = NativeMapBounds(south: 10, west: 179.9, north: 15, east: -179.9)
        precondition(wrapped.gpsBounds(using: projection) == wrapped)
        precondition(NativeMapBounds.world.gpsBounds(using: projection) == .world)
        print("Passed photo-map projection, calibration, viewport and overseas checks.")
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
