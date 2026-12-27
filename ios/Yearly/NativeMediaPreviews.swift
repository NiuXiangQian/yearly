import SwiftUI
import ImageIO
import AVKit

// Decoded images stay in bounded memory; processed previews also persist in the app cache.
@MainActor enum NativeImageCache {
    private final class Entry: NSObject {
        let image: UIImage
        let created = Date()
        init(_ image: UIImage) { self.image = image }
    }
    private static let cache: NSCache<NSString, Entry> = {
        let value = NSCache<NSString, Entry>()
        value.totalCostLimit = 32 * 1024 * 1024
        value.countLimit = 100
        return value
    }()
    private static let disk = NativeLocalCache()
    private static let io = DispatchQueue(label: "family.yearly.image-cache", qos: .utility)
    static func memoryImage(for key: String) -> UIImage? {
        guard let entry = cache.object(forKey: key as NSString), Date().timeIntervalSince(entry.created) < 120 else { return nil }
        return entry.image
    }
    static func image(for key: String, scope: String? = nil) async -> UIImage? {
        if let image = memoryImage(for: key) { return image }
        guard let scope else { return nil }
        let disk = disk
        let image: UIImage? = await withCheckedContinuation { continuation in
            io.async {
                let image = disk.data(scope: scope, key: key, category: "images").flatMap(UIImage.init(data:))
                continuation.resume(returning: image?.preparingForDisplay())
            }
        }
        if let image { insert(image, for: key) }
        return image
    }

    static func insert(_ image: UIImage, for key: String, scope: String? = nil) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        guard cost > 0, cost <= 32 * 1024 * 1024 else { return }
        cache.setObject(Entry(image), forKey: key as NSString, cost: cost)
        if let scope {
            let disk = disk
            io.async {
                if let data = image.pngData() {
                    disk.insert(data, scope: scope, key: key, category: "images", lifetime: 7 * 24 * 60 * 60)
                }
            }
        }
    }
    static func clear() { cache.removeAllObjects() }
}

// Signed media never receives the account Cookie or CSRF token. No shared disk cache.
enum NativeMediaNetwork {
    #if YEARLY_INBOX_TESTS && targetEnvironment(simulator)
    nonisolated(unsafe) static var testProtocol: URLProtocol.Type?
    #endif
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        #if YEARLY_INBOX_TESTS && targetEnvironment(simulator)
        if let testProtocol { config.protocolClasses = [testProtocol] }
        #endif
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: UploadRedirectPolicy(), delegateQueue: nil)
    }()
    static func image(_ url: URL, maximumDimension: Int) async throws -> UIImage {
        let (data, response) = try await session.data(from: url)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw UploadFailure(message: "图片预览暂时不可用，请重试。") }
        return UIImage(cgImage: bitmap)
    }
}

struct NativePreviewVideo: UIViewControllerRepresentable {
    let player: AVPlayer
    let showsControls: Bool
    let onFirstFrame: (AVPlayer) -> Void

    final class Coordinator {
        var readiness: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.videoGravity = .resizeAspect
        controller.showsPlaybackControls = showsControls
        controller.allowsPictureInPicturePlayback = showsControls
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        guard controller.player !== player else { return }
        context.coordinator.readiness?.invalidate()
        controller.player = player
        context.coordinator.readiness = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
            guard change.newValue == true else { return }
            Task { @MainActor in
                guard controller.player === player, controller.isReadyForDisplay else { return }
                onFirstFrame(player)
            }
        }
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.readiness?.invalidate()
        controller.player = nil
    }
}

struct NativeFamilyAvatar: View {
    let session: NativeSession
    let mediaID: Int?
    let name: String
    let pet: Bool
    let color: Color
    var size: CGFloat? = 48
    var cornerRadius: CGFloat?
    var draft: UIImage?
    @State private var remote: UIImage?
    @State private var loadedID: Int?

    private var shape: AnyShape {
        if let cornerRadius { return AnyShape(RoundedRectangle(cornerRadius: cornerRadius)) }
        return AnyShape(Circle())
    }

    var body: some View {
        shape.fill(color.opacity(0.20))
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .overlay {
                if let image = draft ?? (loadedID == mediaID ? remote : nil) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if pet {
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: (size ?? 120) * 0.34))
                        .foregroundStyle(cornerRadius == nil ? color : .primary)
                } else {
                    Text(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1).uppercased())
                        .font(.system(size: (size ?? 120) * 0.36, weight: .semibold))
                        .foregroundStyle(cornerRadius == nil ? color : .primary)
                }
            }
            .clipShape(shape)
            .accessibilityHidden(true)
            .task(id: mediaID) {
                remote = nil
                loadedID = nil
                guard let mediaID,
                      let image = try? await NativeFamilyAvatarImage.load(session: session, mediaID: mediaID, fullSize: false)
                else { return }
                remote = image
                loadedID = mediaID
            }
    }
}

@MainActor enum NativeFamilyAvatarImage {
    private struct Media: Decodable { let files: [NativeMediaFile]? }

    static func load(session: NativeSession, mediaID: Int, fullSize: Bool) async throws -> UIImage {
        guard let account = session.account?.id else { throw CancellationError() }
        let scope = session.cacheScope
        let purpose = fullSize ? "preview" : "thumbnail"
        let key = "avatar|\(session.site.url.absoluteString)|\(account)|\(mediaID)|\(purpose)"
        if let cached = await NativeImageCache.image(for: key, scope: scope) {
            try Task.checkCancellation()
            guard session.account?.id == account else { throw CancellationError() }
            return cached
        }

        let media: Media = try await session.get("/media/\(mediaID)")
        guard let file = media.files?.first(where: { $0.file_role == "preview" })
            ?? media.files?.first(where: { $0.file_role == "original" }) else {
            throw UploadFailure(message: "头像暂时无法查看。")
        }
        let resource = try await session.previewResource(mediaID: mediaID, fileID: file.id, purpose: purpose, waitForReady: true)
        guard let raw = resource.url, let url = AppConfiguration.httpsURL(raw) else {
            throw UploadFailure(message: "头像预览暂时不可用。")
        }
        let image = try await NativeMediaNetwork.image(url, maximumDimension: fullSize ? 2048 : 480)
        try Task.checkCancellation()
        guard session.account?.id == account else { throw CancellationError() }
        NativeImageCache.insert(image, for: key, scope: scope)
        return image
    }
}
