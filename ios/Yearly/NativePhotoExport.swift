import Foundation
import Photos

enum NativePhotoExport {
    @MainActor static func save(_ item: NativeTimelineItem, session: NativeSession) async throws {
        guard let owner = session.account?.id, let primary = item.primary else {
            throw UploadFailure(message: "找不到可保存的预览。")
        }
        let firstType: PHAssetResourceType = item.media_type == "video" ? .video : .photo
        var previews = [(primary, firstType)]
        var contentID: String?
        if item.media_type == "live_photo" {
            guard let motion = item.motion else { throw UploadFailure(message: "缺少配对资源，无法保存完整实况照片。") }
            previews.append((motion, .pairedVideo))
            contentID = UUID().uuidString
        }
        let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
            throw UploadFailure(message: "请在系统设置中允许「\(AppConfiguration.displayName)」添加照片。")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let encoder = NativePreviewEncoder(item)
        let filename = (primary.original_filename as NSString).lastPathComponent as NSString
        var resources: [(url: URL, name: String, type: PHAssetResourceType)] = []
        for (file, type) in previews {
            let resource = try await session.previewResource(mediaID: item.id, fileID: file.id, purpose: "preview")
            guard let url = resource.url.flatMap(AppConfiguration.httpsURL) else {
                throw UploadFailure(message: resource.message ?? "预览暂时无法下载，请稍后重试。")
            }
            let (temporary, response) = try await NativeMediaNetwork.session.download(from: url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw UploadFailure(message: "预览下载失败，请重试。")
            }
            let ext = type == .photo ? "jpg" : "mov"
            let output = directory.appendingPathComponent(String(file.id)).appendingPathExtension(ext)
            if type == .photo {
                try await encoder.writePhoto(from: temporary, to: output, contentID: contentID)
            } else {
                let input = directory.appendingPathComponent(String(file.id)).appendingPathExtension("mp4")
                try FileManager.default.moveItem(at: temporary, to: input)
                try await encoder.writeVideo(from: input, to: output, contentID: contentID)
            }
            resources.append((output, filename.deletingPathExtension + "-预览." + ext, type))
        }
        try Task.checkCancellation()
        guard session.account?.id == owner else { throw CancellationError() }
        let prepared = resources
        let date = encoder.creationDate, location = encoder.location
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if let date { request.creationDate = date }
            if let location { request.location = location }
            for resource in prepared {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                options.originalFilename = resource.name
                request.addResource(with: resource.type, fileURL: resource.url, options: options)
            }
        }
    }
}
