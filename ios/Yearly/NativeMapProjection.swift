import MapKit

enum NativeMapProjection: Equatable {
    case wgs84
    case gcj02

    func mapCoordinate(for gps: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        guard self == .gcj02, MainlandMapBoundary.contains(gps) else { return gps }
        return Self.shift(gps)
    }

    func gpsCoordinate(for map: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        guard self == .gcj02, MainlandMapBoundary.couldContain(map) else { return map }
        var gps = map
        for _ in 0..<4 {
            let projected = Self.shift(gps)
            gps.latitude += map.latitude - projected.latitude
            gps.longitude += map.longitude - projected.longitude
        }
        return MainlandMapBoundary.contains(gps) ? gps : map
    }

    private static func shift(_ gps: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let x = gps.longitude - 105
        let y = gps.latitude - 35
        let pi = Double.pi
        let radiansPerDegree = pi / 180
        let common = (20 * sin(6 * x * pi) + 20 * sin(2 * x * pi)) * 2 / 3
        let latitudeOffset = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x)) + common
            + (20 * sin(y * pi) + 40 * sin(y * pi / 3)) * 2 / 3
            + (160 * sin(y * pi / 12) + 320 * sin(y * pi / 30)) * 2 / 3
        let longitudeOffset = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x)) + common
            + (20 * sin(x * pi) + 40 * sin(x * pi / 3)) * 2 / 3
            + (150 * sin(x * pi / 12) + 300 * sin(x * pi / 30)) * 2 / 3
        let latitude = gps.latitude * radiansPerDegree
        let radius = 6_378_245.0
        let eccentricitySquared = 0.006693421622965943
        let curvature = 1 - eccentricitySquared * pow(sin(latitude), 2)
        return CLLocationCoordinate2D(
            latitude: gps.latitude + latitudeOffset * pow(curvature, 1.5) / (radius * (1 - eccentricitySquared) * radiansPerDegree),
            longitude: gps.longitude + longitudeOffset * sqrt(curvature) / (radius * cos(latitude) * radiansPerDegree)
        )
    }

    // The two public basemap positions of Beijing's Fangzhuang station are about 557 m apart.
    static let calibrationGPS = CLLocationCoordinate2D(latitude: 39.8646354, longitude: 116.4339348)
    static let calibrationAmap = CLLocationCoordinate2D(latitude: 39.865864, longitude: 116.440244)

    static func calibrated(from points: [CLLocationCoordinate2D]) -> Self? {
        func matches(_ coordinate: CLLocationCoordinate2D) -> Bool {
            let reference = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            return points.contains {
                reference.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) < 100
            }
        }
        switch (matches(calibrationGPS), matches(calibrationAmap)) {
        case (true, false): return .wgs84
        case (false, true): return .gcj02
        default: return nil
        }
    }

    static func fallback(region: String?) -> Self {
        region == "CN" ? .gcj02 : .wgs84
    }
}

private enum MainlandMapBoundary {
    private static let scale = 10_000.0
    private static let polygons: [(path: CGPath, bounds: CGRect)] = {
        // Generated from the same Natural Earth country boundary used by the media map API.
        guard let url = Bundle.main.url(forResource: "MainlandMapBoundary", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let polygons = try? JSONDecoder().decode([[[[Int]]]].self, from: data) else { return [] }
        return polygons.map { rings in
            let path = CGMutablePath()
            for ring in rings {
                let points = ring.compactMap { point -> CGPoint? in
                    guard point.count == 2 else { return nil }
                    return CGPoint(x: Double(point[0]) / scale, y: Double(point[1]) / scale)
                }
                guard points.count >= 4 else { continue }
                path.addLines(between: points)
                path.closeSubpath()
            }
            return (path, path.boundingBoxOfPath)
        }
    }()

    static func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        let point = CGPoint(x: coordinate.longitude, y: coordinate.latitude)
        return polygons.contains { $0.bounds.contains(point) && $0.path.contains(point, using: .evenOdd) }
    }

    static func couldContain(_ coordinate: CLLocationCoordinate2D) -> Bool {
        let point = CGPoint(x: coordinate.longitude, y: coordinate.latitude)
        return polygons.contains { $0.bounds.insetBy(dx: -0.02, dy: -0.02).contains(point) }
    }
}

@MainActor
final class NativeMapProjectionResolver {
    static let shared = NativeMapProjectionResolver()
    private var lastResult: (projection: NativeMapProjection, date: Date)?
    private var pending: Task<NativeMapProjection?, Never>?

    private init() {}

    func resolve() async -> NativeMapProjection {
        if let lastResult, Date().timeIntervalSince(lastResult.date) < 600 { return lastResult.projection }
        // Search and tile loading can fail independently. Keep the last verified mode,
        // or use the system region for a cold start until a lookup succeeds.
        let fallback = lastResult?.projection ?? NativeMapProjection.fallback(region: Locale.current.region?.identifier)
        if let pending { return await pending.value ?? fallback }

        let lookup = Task { () -> NativeMapProjection? in
            if let projection = await Self.search("方庄地铁站", timeout: 3) { return projection }
            return await Self.search("方庄站", timeout: 2)
        }
        pending = lookup
        let detected = await lookup.value
        pending = nil
        if let detected { lastResult = (detected, Date()) }
        return detected ?? fallback
    }

    private static func search(_ query: String, timeout: TimeInterval) async -> NativeMapProjection? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: NativeMapProjection.calibrationAmap,
                                           latitudinalMeters: 2_000, longitudinalMeters: 2_000)
        let search = MKLocalSearch(request: request)
        return await withCheckedContinuation { continuation in
            var finished = false
            func complete(_ result: NativeMapProjection?) {
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            search.start { response, _ in
                let positions = response?.mapItems.compactMap { item -> CLLocationCoordinate2D? in
                    guard let name = item.name, name == "方庄" || name == "方庄站" || name == "方庄地铁站" ||
                            name == "方庄(地铁站)" || name == "Fangzhuang Station" || name == "Fangzhuang" else { return nil }
                    if #available(iOS 26, macOS 26, *) { return item.location.coordinate }
                    return item.placemark.coordinate
                } ?? []
                DispatchQueue.main.async { complete(NativeMapProjection.calibrated(from: positions)) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                guard !finished else { return }
                complete(nil)
                search.cancel()
            }
        }
    }
}

struct NativeMapBounds: Decodable, Hashable {
    let south: Double
    let west: Double
    let north: Double
    let east: Double

    static let world = Self(south: -85, west: -180, north: 85, east: 180)

    private static func longitude(_ value: Double) -> Double {
        let wrapped = (value + 180).truncatingRemainder(dividingBy: 360)
        return (wrapped < 0 ? wrapped + 360 : wrapped) - 180
    }

    init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south
        self.west = west
        self.north = north
        self.east = east
    }

    init?(visibleRect rect: MKMapRect) {
        let worldWidth = MKMapSize.world.width
        guard !rect.isNull, !rect.isEmpty, rect.width.isFinite, rect.height.isFinite else { return nil }
        north = MKMapPoint(x: 0, y: max(0, rect.minY)).coordinate.latitude
        south = MKMapPoint(x: 0, y: min(worldWidth, rect.maxY)).coordinate.latitude
        if rect.width >= worldWidth {
            west = -180
            east = 180
        } else {
            west = Self.longitude(rect.minX / worldWidth * 360 - 180)
            east = Self.longitude(rect.maxX / worldWidth * 360 - 180)
        }
        guard south < north else { return nil }
    }

    var longitudeSpan: Double { east >= west ? east - west : east - west + 360 }

    func cameraRegion(padded: Bool, projection: NativeMapProjection) -> MKCoordinateRegion {
        let mapBounds = converted(using: projection, coordinate: projection.mapCoordinate)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: min(85, max(-85, (mapBounds.south + mapBounds.north) / 2)),
                                           longitude: Self.longitude(mapBounds.west + mapBounds.longitudeSpan / 2)),
            span: MKCoordinateSpan(latitudeDelta: min(170, max(0.008, (mapBounds.north - mapBounds.south) * (padded ? 1.27 : 1))),
                                   longitudeDelta: min(360, max(0.008, mapBounds.longitudeSpan * (padded ? 1.34 : 1))))
        )
    }

    func gpsBounds(using projection: NativeMapProjection) -> Self {
        converted(using: projection, coordinate: projection.gpsCoordinate)
    }

    private func converted(using projection: NativeMapProjection,
                           coordinate: (CLLocationCoordinate2D) -> CLLocationCoordinate2D) -> Self {
        guard projection == .gcj02, longitudeSpan < 360 else { return self }
        let right = west + longitudeSpan
        let steps = max(2, min(32, Int(ceil(max(longitudeSpan, north - south) / 0.03))))
        var latitudes: [Double] = []
        var longitudes: [Double] = []
        var changed = false
        func include(_ latitude: Double, _ longitude: Double) {
            let wrapped = Self.longitude(longitude)
            let output = coordinate(CLLocationCoordinate2D(latitude: latitude, longitude: wrapped))
            let offset = Self.longitude(output.longitude - wrapped)
            changed = changed || output.latitude != latitude || offset != 0
            latitudes.append(output.latitude)
            longitudes.append(longitude + offset)
        }
        for step in 0...steps {
            let fraction = Double(step) / Double(steps)
            let longitude = west + longitudeSpan * fraction
            let latitude = south + (north - south) * fraction
            include(south, longitude)
            include(north, longitude)
            include(latitude, west)
            include(latitude, right)
        }
        guard changed, let bottom = latitudes.min(), let top = latitudes.max(),
              let left = longitudes.min(), let right = longitudes.max() else { return self }
        // A small margin covers the curvature between samples at street scale.
        let margin = 0.00004
        let (west, east) = right - left + 2 * margin >= 360
            ? (-180.0, 180.0) : (Self.longitude(left - margin), Self.longitude(right + margin))
        return Self(south: max(-90, bottom - margin), west: west, north: min(90, top + margin), east: east)
    }

    var query: [URLQueryItem] {
        [URLQueryItem(name: "south", value: String(south)), URLQueryItem(name: "west", value: String(west)),
         URLQueryItem(name: "north", value: String(north)), URLQueryItem(name: "east", value: String(east))]
    }
}
