import ImageIO
import SwiftUI

/// A photo from bytes, decoded once off the main thread at no more than `maxPixels` on its long side.
/// Decoding a 12 MP photo in `body` costs tens of milliseconds and about 48 MB on every render; this
/// decodes it once, and the result stays in a small shared cache while it scrolls on and off screen.
public struct DownsampledImage<Failure: View>: View {
    let data: Data
    let maxPixels: CGFloat
    let failure: Failure

    @State private var image: CGImage?
    @State private var failed = false
    @State private var shownKey: DownsampledImageCache.Key?

    public init(data: Data, maxPixels: CGFloat = 2048, @ViewBuilder failure: () -> Failure) {
        self.data = data
        self.maxPixels = maxPixels
        self.failure = failure()
    }

    public var body: some View {
        let key = DownsampledImageCache.Key(data: data, maxPixels: maxPixels)
        Group {
            if let image, shownKey == key {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed, shownKey == key {
                failure
            } else if let cached = DownsampledImageCache.shared.image(for: key) {
                Image(decorative: cached, scale: 1).resizable().scaledToFit()
            } else {
                Color.clear
            }
        }
        .task(id: key) {
            let bytes = data
            let decoded = await Task.detached(priority: .userInitiated) {
                DownsampledImageCache.decode(bytes, maxPixels: key.maxPixels)
            }.value
            guard !Task.isCancelled else { return }
            if let decoded { DownsampledImageCache.shared.store(decoded, for: key) }
            image = decoded
            failed = decoded == nil
            shownKey = key
        }
    }
}

public extension DownsampledImage where Failure == EmptyView {
    init(data: Data, maxPixels: CGFloat = 2048) {
        self.init(data: data, maxPixels: maxPixels) { EmptyView() }
    }
}

/// Decoded photos, bounded by cost so a long chat can't grow memory without limit.
final class DownsampledImageCache: @unchecked Sendable {
    static let shared = DownsampledImageCache()

    /// A photo's bytes are told apart by their size and a hash of their start and end, which is cheap
    /// for megabytes of data and enough to tell photos in one app session apart.
    struct Key: Hashable, Sendable {
        let count: Int
        let head: Int
        let maxPixels: CGFloat

        init(data: Data, maxPixels: CGFloat) {
            count = data.count
            var hasher = Hasher()
            hasher.combine(data.prefix(256))
            hasher.combine(data.suffix(256))
            head = hasher.finalize()
            self.maxPixels = maxPixels
        }
    }

    private final class Box {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache: NSCache<NSData, Box> = {
        let cache = NSCache<NSData, Box>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private func name(_ key: Key) -> NSData {
        withUnsafeBytes(of: key.hashValue) { NSData(bytes: $0.baseAddress, length: $0.count) }
    }

    func image(for key: Key) -> CGImage? {
        cache.object(forKey: name(key))?.image
    }

    func store(_ image: CGImage, for key: Key) {
        cache.setObject(Box(image), forKey: name(key), cost: image.bytesPerRow * image.height)
    }

    static func decode(_ data: Data, maxPixels: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Decision B13 (F17): shared remote image loader that downloads bounded bytes, downsamples off the main
/// actor to `maxPixels`, and caches the decoded thumbnail in `DownsampledImageCache`.
public struct RemoteDownsampledImage<Placeholder: View, Failure: View>: View {
    public static var maxBytes: Int { 10 * 1024 * 1024 }

    let url: URL?
    let maxPixels: CGFloat
    let placeholder: Placeholder
    let failure: Failure

    @State private var image: CGImage?
    @State private var failed = false
    @State private var loadedURL: URL?

    public init(
        url: URL?,
        maxPixels: CGFloat = 512,
        @ViewBuilder placeholder: () -> Placeholder,
        @ViewBuilder failure: () -> Failure
    ) {
        self.url = url
        self.maxPixels = maxPixels
        self.placeholder = placeholder()
        self.failure = failure()
    }

    public init(
        url: URL?,
        maxPixels: CGFloat = 512,
        @ViewBuilder placeholder: () -> Placeholder
    ) where Failure == Placeholder {
        self.init(url: url, maxPixels: maxPixels, placeholder: placeholder, failure: placeholder)
    }

    public var body: some View {
        FadingPicture(loadedURL == url ? image : nil) { image in
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } placeholder: {
            if failed, loadedURL == url {
                failure
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let target = url, let scheme = target.scheme?.lowercased(), scheme == "https" else {
                image = nil
                failed = url != nil
                loadedURL = url
                return
            }
            if loadedURL != target {
                image = nil
                failed = false
                loadedURL = target
            }
            let maxPx = maxPixels
            let maxBytes = Self.maxBytes
            let decoded = await Self.fetchAndDecode(url: target, maxPixels: maxPx, maxBytes: maxBytes)
            guard !Task.isCancelled, loadedURL == target else { return }
            image = decoded
            failed = decoded == nil
        }
    }

    nonisolated private static func fetchAndDecode(url: URL, maxPixels: CGFloat, maxBytes: Int) async -> CGImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (stream, response) = try? await URLSession.shared.bytes(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        if http.expectedContentLength > Int64(maxBytes) { return nil }
        var bytes = Data()
        do {
            for try await byte in stream {
                if Task.isCancelled { return nil }
                if bytes.count >= maxBytes { return nil }
                bytes.append(byte)
            }
        } catch {
            return nil
        }
        guard !Task.isCancelled, !bytes.isEmpty else { return nil }
        let key = DownsampledImageCache.Key(data: bytes, maxPixels: maxPixels)
        if let cached = DownsampledImageCache.shared.image(for: key) { return cached }
        guard let made = DownsampledImageCache.decode(bytes, maxPixels: maxPixels) else { return nil }
        DownsampledImageCache.shared.store(made, for: key)
        return made
    }
}
