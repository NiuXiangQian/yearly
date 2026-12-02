import AVFoundation
import ImageIO

@main struct NativePreviewExportTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let preview = try await SharedMediaFixtures.create(in: root)
        let item = try JSONDecoder().decode(NativeTimelineItem.self, from: Data("""
        {"id": 1, "taken_at_local": "2022-05-06T07:00:00", "taken_offset_minutes": 480,
         "corrected_taken_at_local": "2022-05-06T09:11:04", "corrected_offset_minutes": -240,
         "latitude": -33.125, "longitude": -71.5, "altitude": -2.5, "capture_location": "测试海岸",
         "device_make": "Apple", "device_model": "iPhone 15", "remark": "测试备注", "tags": ["海边"],
         "metadata": {"raw_metadata": {"original": {"LensModel": "Wide Camera", "ISO": 160,
           "FNumber": 1.6, "FocalLength": 4.2, "ExposureTime": "1/200", "{MakerApple}": {"64": {"_1": 15, "_3": 4}}}}}}
        """.utf8))
        let encoder = NativePreviewEncoder(item)
        precondition(encoder.creationDate == ISO8601DateFormatter().date(from: "2022-05-06T13:11:04Z"))
        precondition(encoder.location?.coordinate.longitude == -71.5)
        let photo = root.appendingPathComponent("preview.jpg")
        let motion = root.appendingPathComponent("preview.mov")
        let id = UUID().uuidString
        try await encoder.writePhoto(from: preview.photo, to: photo, contentID: id)
        try await encoder.writeVideo(from: preview.movie, to: motion, contentID: id)

        let photoMetadata = try OriginalMetadata.image(photo)
        let fields = OriginalMetadata.fields(photoMetadata)
        precondition(fields["original_taken_at_local"] as? String == "2022-05-06T09:11:04")
        precondition(fields["original_offset_minutes"] as? Int == -240)
        precondition(fields["latitude"] as? Double == -33.125 && fields["longitude"] as? Double == -71.5)
        precondition(fields["altitude"] as? Double == -2.5)
        precondition(photoMetadata["LensModel"] as? String == "Wide Camera")
        precondition(photoMetadata["ContentIdentifier"] as? String == id)
        precondition((photoMetadata["XMP"] as? [String: Any])?["yearly:PhotographicStyle"] as? String == "暖色")
        let maker = photoMetadata["{MakerApple}"] as? [String: Any]
        precondition((maker?["64"] as? [String: Double])?["_1"] == 15)

        let motionMetadata = try await OriginalMetadata.movie(motion)
        precondition(motionMetadata["com.apple.quicktime.content.identifier"] as? String == id)
        precondition(motionMetadata["com.apple.quicktime.creationdate"] as? String == "2022-05-06T09:11:04-04:00")
        precondition(motionMetadata["com.refblogs.yearly.photographic-style"] as? String == "暖色")
        let motionFields = OriginalMetadata.fields(motionMetadata)
        precondition(motionFields["latitude"] as? Double == -33.125 && motionFields["altitude"] as? Double == -2.5)
        let movie = AVURLAsset(url: motion)
        let tracks = try await movie.loadTracks(withMediaType: .metadata)
        precondition(tracks.count == 1)
        let reader = try AVAssetReader(asset: movie)
        let metadata = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil)
        let marker = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: metadata)
        reader.add(metadata)
        precondition(reader.startReading())
        let group = marker.nextTimedMetadataGroup()
        precondition(group?.items.first?.identifier?.rawValue == "mdta/com.apple.quicktime.still-image-time")
        precondition(group?.timeRange.start.seconds == 0.5)

        var unknown = item
        unknown.time_unknown = true
        let withoutTime = NativePreviewEncoder(unknown)
        precondition(withoutTime.creationDate == nil)
        let ordinary = root.appendingPathComponent("video.mov")
        try await withoutTime.writeVideo(from: preview.movie, to: ordinary, contentID: nil)
        let ordinaryMetadata = try await OriginalMetadata.movie(ordinary)
        precondition(ordinaryMetadata["com.apple.quicktime.content.identifier"] == nil)
        precondition(ordinaryMetadata["com.apple.quicktime.creationdate"] == nil)
        precondition(ordinaryMetadata["Duration"] as? Double == 1)
        print("Preview export: corrected time, GPS, camera and style metadata, Live Photo pairing and unknown dates passed.")
    }
}
