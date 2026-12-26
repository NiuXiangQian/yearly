import MapKit

@main
struct NativeMapProjectionTests {
    static func main() {
        // Independent reference points from the two basemaps at Beijing's Fangzhuang station.
        let gps = CLLocationCoordinate2D(latitude: 39.8646354, longitude: 116.4339348)
        let station = CLLocationCoordinate2D(latitude: 39.865864, longitude: 116.440244)
        let projection = NativeMapProjection.mapKit(region: "US", timeZoneID: "Asia/Shanghai")
        let display = projection.mapCoordinate(for: gps)
        precondition(display.longitude - gps.longitude > 0.006, "Beijing pins should move east")
        precondition(distance(display, station) < 25, "Pin should align with the public station")
        precondition(distance(projection.gpsCoordinate(for: display), gps) < 0.01, "Projection round trip")
        precondition(NativeMapProjection.mapKit(region: "CN", timeZoneID: "Asia/Shanghai") == projection)
        precondition(NativeMapProjection.mapKit(region: "CN", timeZoneID: "GMT+0800") == projection)
        precondition(NativeMapProjection.mapKit(region: nil, timeZoneID: "Asia/Urumqi") == projection)

        for (region, zone) in [("HK", "Asia/Hong_Kong"), ("SG", "Asia/Singapore"), ("TW", "Asia/Taipei"),
                               ("US", "America/Los_Angeles")] {
            let international = NativeMapProjection.mapKit(region: region, timeZoneID: zone)
            precondition(distance(international.mapCoordinate(for: gps), gps) < 0.01, "International basemap")
        }

        for (latitude, longitude) in [(37.5665, 126.9780), (22.2819, 114.1584), (25.0330, 121.5654),
                                      (22.1987, 113.5439), (47.9188, 106.9176), (37.7726, -122.4602)] {
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            precondition(distance(projection.mapCoordinate(for: point), point) < 0.01, "Use the original point outside the conversion area")
            precondition(distance(projection.gpsCoordinate(for: point), point) < 0.01, "Preserve external viewport boundaries")
        }

        for (latitude, longitude) in [(gps.latitude, gps.longitude), (31.23, 121.47), (23.13, 113.26),
                                      (30.67, 104.07), (43.82, 87.61), (20.02, 110.35)] {
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            let pin = projection.mapCoordinate(for: point)
            let single = NativeMapBounds(south: latitude, west: longitude, north: latitude, east: longitude)
            let camera = single.cameraRegion(padded: false, projection: projection)
            precondition(distance(point, pin) > 50, "Mainland marker must use the local correction")
            precondition(distance(camera.center, pin) < 0.01, "Camera and marker use the same coordinates")
            precondition(distance(projection.gpsCoordinate(for: pin), point) < 0.01, "Zoom preserves original GPS")
        }

        let visible = NativeMapBounds(south: station.latitude - 0.001, west: station.longitude - 0.001,
                                      north: station.latitude + 0.001, east: station.longitude + 0.001)
        let query = visible.gpsBounds(using: projection)
        precondition(visible.west > gps.longitude && query.west < gps.longitude && query.east > gps.longitude)
        precondition(query.south < gps.latitude && query.north > gps.latitude)
        let edgeGPS = CLLocationCoordinate2D(latitude: gps.latitude, longitude: query.west + 0.0001)
        let edgeDisplay = projection.mapCoordinate(for: edgeGPS)
        precondition(edgeDisplay.longitude > visible.west && edgeDisplay.longitude < visible.east)
        let wrapped = NativeMapBounds(south: 10, west: 179.9, north: 15, east: -179.9)
        precondition(wrapped.gpsBounds(using: projection) == wrapped)
        precondition(NativeMapBounds.world.gpsBounds(using: projection) == .world)
        print("Passed offline photo-map projection, capture pin, viewport and overseas checks.")
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}
