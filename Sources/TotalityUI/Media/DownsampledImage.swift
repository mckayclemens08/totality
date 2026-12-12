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
