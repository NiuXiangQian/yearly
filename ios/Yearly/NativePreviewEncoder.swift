import AVFoundation
import CoreLocation
import ImageIO
import UniformTypeIdentifiers

struct NativePreviewEncoder {
    let item: NativeTimelineItem
    let location: CLLocation?
    let creationDate: Date?
    private let wallTime: String?
    private let timeOffset: String?
    private var settings: NativeCaptureSettings? { item.metadata?.raw_metadata }
    private var place: String? { [item.capture_location, item.location_name].compactMap { $0 }.first { !$0.isEmpty } }

    init(_ item: NativeTimelineItem) {
        self.item = item
        let taken = item.time_unknown == true ? nil : OriginalMetadata.wallTime(item.corrected_taken_at_local ?? item.taken_at_local)
        wallTime = taken
        let minutes = item.corrected_taken_at_local == nil ? item.taken_offset_minutes : item.corrected_offset_minutes
        timeOffset = minutes.map {
            String(format: "%@%02lld:%02lld", $0 < 0 ? "-" : "+", abs($0 / 60), abs($0 % 60))
        }
        if let taken, let timeOffset {
            creationDate = ISO8601DateFormatter().date(from: taken + timeOffset)
        } else {
            creationDate = nil
        }
        if let latitude = item.latitude, let longitude = item.longitude,
           CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) {
            location = CLLocation(latitude: latitude, longitude: longitude)
        } else {
            location = nil
        }
    }

    func writePhoto(from source: URL, to output: URL, contentID: String?) async throws {
        let failure = UploadFailure(message: "无法保存图片预览，请重试。")
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              let bitmap = CGImageSourceCreateImageAtIndex(image, 0, nil),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw failure
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        var exif: [CFString: Any] = [:]
        if let wallTime {
            exif[kCGImagePropertyExifDateTimeOriginal] = wallTime.prefix(10).replacingOccurrences(of: "-", with: ":") + " " + wallTime.suffix(8)
            exif[kCGImagePropertyExifOffsetTimeOriginal] = timeOffset
        }
        exif[kCGImagePropertyExifLensModel] = settings?.lens
        exif[kCGImagePropertyExifISOSpeedRatings] = settings?.iso.map { [$0] }
        exif[kCGImagePropertyExifFocalLength] = settings?.focalLength
        exif[kCGImagePropertyExifFocalLenIn35mmFilm] = settings?.equivalentFocalLength
        exif[kCGImagePropertyExifFNumber] = settings?.aperture
        exif[kCGImagePropertyExifExposureBiasValue] = settings?.exposureBias
        exif[kCGImagePropertyExifExposureTime] = settings?.exposureTime
        properties[kCGImagePropertyExifDictionary] = exif

        var tiff: [CFString: Any] = [:]
        tiff[kCGImagePropertyTIFFMake] = item.device_make
        tiff[kCGImagePropertyTIFFModel] = item.device_model
        properties[kCGImagePropertyTIFFDictionary] = tiff
        if let coordinate = location?.coordinate {
            var gps: [CFString: Any] = [
                kCGImagePropertyGPSLatitude: abs(coordinate.latitude),
                kCGImagePropertyGPSLatitudeRef: coordinate.latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(coordinate.longitude),
                kCGImagePropertyGPSLongitudeRef: coordinate.longitude < 0 ? "W" : "E",
            ]
            if let altitude = item.altitude {
                gps[kCGImagePropertyGPSAltitude] = abs(altitude)
                gps[kCGImagePropertyGPSAltitudeRef] = altitude < 0 ? 1 : 0
            }
            properties[kCGImagePropertyGPSDictionary] = gps
        }

        var iptc: [CFString: Any] = [:]
        iptc[kCGImagePropertyIPTCObjectName] = item.title
        iptc[kCGImagePropertyIPTCCaptionAbstract] = item.remark
        iptc[kCGImagePropertyIPTCKeywords] = item.tags
        iptc[kCGImagePropertyIPTCSubLocation] = place
        properties[kCGImagePropertyIPTCDictionary] = iptc

        var maker: [String: Any] = [:]
        maker["17"] = contentID
        if let style = settings?.appleStyle {
            maker["64"] = try PropertyListSerialization.data(fromPropertyList: style, format: .binary, options: 0)
        }
        if !maker.isEmpty { properties[kCGImagePropertyMakerAppleDictionary] = maker }

        if let style = settings?.photographicStyle {
            let metadata = CGImageMetadataCreateMutable()
            guard CGImageMetadataRegisterNamespaceForPrefix(metadata, "https://github.com/NiuXiangQian/yearly/metadata/1.0/" as CFString, "yearly" as CFString, nil),
                  CGImageMetadataSetValueWithPath(metadata, nil, "yearly:PhotographicStyle" as CFString, style as CFString) else { throw failure }
            CGImageDestinationAddImageAndMetadata(destination, bitmap, metadata, properties as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, bitmap, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw failure }
    }

    func writeVideo(from source: URL, to output: URL, contentID: String?) async throws {
        let failure = UploadFailure(message: "无法保存视频预览，请重试。")
        let asset = AVURLAsset(url: source)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw failure }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        writer.metadata = movieMetadata(contentID: contentID)
        var tracks: [(input: AVAssetWriterInput, output: AVAssetReaderTrackOutput)] = []
        for track in [video] + audio {
            let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            trackOutput.alwaysCopiesSampleData = false
            let format = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: format)
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard reader.canAdd(trackOutput), writer.canAdd(input) else { throw failure }
            reader.add(trackOutput)
            writer.add(input)
            tracks.append((input, trackOutput))
        }

        var still: (input: AVAssetWriterInput, adaptor: AVAssetWriterInputMetadataAdaptor, group: AVTimedMetadataGroup)?
        if contentID != nil {
            let identifier = AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.still-image-time")
            var format: CMMetadataFormatDescription?
            guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: identifier.rawValue,
                                          kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8]] as CFArray,
                formatDescriptionOut: &format) == noErr else { throw failure }
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
            guard writer.canAdd(input) else { throw failure }
            writer.add(input)
            input.addTrackAssociation(withTrackOf: tracks[0].input, type: AVAssetTrack.AssociationType.metadataReferent.rawValue)
            let marker = AVMutableMetadataItem()
            marker.identifier = identifier
            marker.dataType = kCMMetadataBaseDataType_SInt8 as String
            marker.value = NSNumber(value: Int8(0))
            // The transcoded preview has no original marker. Use the middle of its video track.
            let range = try await video.load(.timeRange)
            let midpoint = range.start + CMTimeMultiplyByFloat64(range.duration, multiplier: 0.5)
            let duration = CMTimeMinimum(CMTime(value: 1, timescale: 30), range.end - midpoint)
            let group = AVTimedMetadataGroup(items: [marker], timeRange: CMTimeRange(start: midpoint, duration: duration))
            still = (input, adaptor, group)
        }

        guard reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? failure }
        writer.startSession(atSourceTime: .zero)
        if let still {
            guard still.adaptor.append(still.group) else { throw writer.error ?? failure }
            still.input.markAsFinished()
        }
        // Copy the compressed samples and keep audio and video in step as the writer accepts data.
        while !tracks.isEmpty {
            try Task.checkCancellation()
            guard reader.status != .failed, writer.status == .writing else { throw reader.error ?? writer.error ?? failure }
            var advanced = false
            for index in tracks.indices.reversed() where tracks[index].input.isReadyForMoreMediaData {
                let track = tracks[index]
                if let sample = track.output.copyNextSampleBuffer() {
                    guard track.input.append(sample) else { throw writer.error ?? failure }
                } else {
                    track.input.markAsFinished()
                    tracks.remove(at: index)
                }
                advanced = true
            }
            if !advanced { try await Task.sleep(for: .milliseconds(2)) }
        }
        guard reader.status != .failed else { throw reader.error ?? failure }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
    }

    private func movieMetadata(contentID: String?) -> [AVMetadataItem] {
        let coordinates = location.map {
            String(format: "%+010.6f%+011.6f", $0.coordinate.latitude, $0.coordinate.longitude)
                + (item.altitude.map { String(format: "%+.3f", $0) } ?? "") + "/"
        }
        let fields: [(AVMetadataIdentifier, String?)] = [
            (.quickTimeMetadataCreationDate, wallTime.map { $0 + (timeOffset ?? "") }),
            (.quickTimeMetadataLocationISO6709, coordinates),
            (.quickTimeMetadataLocationName, place),
            (.quickTimeMetadataTitle, item.title),
            (.quickTimeMetadataDescription, item.remark),
            (.quickTimeMetadataKeywords, item.tags?.joined(separator: ", ")),
            (.quickTimeMetadataMake, item.device_make),
            (.quickTimeMetadataModel, item.device_model),
            (AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.camera.lens_model"), settings?.lens),
            (AVMetadataIdentifier(rawValue: "mdta/com.refblogs.yearly.photographic-style"), settings?.photographicStyle),
            (.quickTimeMetadataContentIdentifier, contentID),
        ]
        return fields.compactMap { identifier, text in
            guard let text, !text.isEmpty else { return nil }
            let field = AVMutableMetadataItem()
            field.identifier = identifier
            field.dataType = kCMMetadataBaseDataType_UTF8 as String
            field.value = text as NSString
            return field
        }
    }
}
