import ImageIO
import SwiftUI
import TotalityUI

/// Privacy-safe ephemeral thumbnail cache (`URLSessionConfiguration.ephemeral`, no cookies, HTTPS only).
@MainActor
private final class NewsStoryImageCache {
    static let shared = NewsStoryImageCache()
    private let cache = NSCache<NSString, CGImage>()
    private init() {
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 128
    }

    private func cacheKey(for url: URL, maxPixel: Int) -> NSString {
        "\(url.absoluteString)|\(maxPixel)" as NSString
    }

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    func cached(for url: URL, maxPixel: Int) -> CGImage? {
        cache.object(forKey: cacheKey(for: url, maxPixel: maxPixel))
    }

    func load(url: URL, maxPixel: Int) async -> CGImage? {
        let key = cacheKey(for: url, maxPixel: maxPixel)
        if let existing = cache.object(forKey: key) { return existing }
        guard NewsNetwork.allows(url) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("TotalityNews/1.0", forHTTPHeaderField: "User-Agent")
        guard let decoded = await Self.fetch(req, maxPixel: maxPixel) else { return nil }
        cache.setObject(decoded, forKey: key, cost: decoded.bytesPerRow * decoded.height)
        return decoded
    }

    /// Downloads and shrinks one picture off the main thread, stopping as soon as it passes 4 MB.
    @concurrent private nonisolated static func fetch(_ request: URLRequest, maxPixel: Int) async -> CGImage? {
        let limit = 4 * 1024 * 1024
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.expectedContentLength <= limit
        else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
        } catch {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Real article photo when available from RSS / GDELT `socialimage` (fetched without cookies),
/// falling back gracefully to an editorial vector emblem when an article has no image.
struct NewsStoryArtwork: View {
    let article: NewsArticle
    let featured: Bool
    var homeScene: String? = nil
    @State private var loadedImage: CGImage?
    @State private var loadedURL: URL?

    private var symbol: String {
        let source = article.source.lowercased()
        let headline = article.title.lowercased()
        if source.contains("weather") || headline.contains("advisory") || headline.contains("weather") { return "cloud.sun" }
        if source.contains("nasa") || headline.contains("space") { return "sparkles" }
        if source.contains("federal reserve") || headline.contains("economy") { return "chart.line.uptrend.xyaxis" }
        if source.contains("earthquake") { return "waveform.path" }
        if source.contains("census") { return "person.3" }
        return "globe.americas"
    }

    var body: some View {
        let theme = Theme.current
        let image = displayedImage
        let thumbnail = homeScene == nil ? Metric.newsThumb : Metric.homeNewsThumb
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else if let homeScene {
                SceneArt(homeScene)
            } else if featured {
                Color.clear
            } else {
                theme.surface.color
                Image(systemName: symbol)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
        .frame(width: featured ? nil : thumbnail.width, height: featured ? (image == nil ? 0 : Space.s8 * 3) : thumbnail.height)
        .frame(maxWidth: featured ? .infinity : nil)
        .clipped()
        .clipShape(.rect(cornerRadius: featured ? Radius.md : Radius.sm))
        .accessibilityHidden(true)
        .task(id: article.imageURL) {
            guard let url = article.imageURL else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            let pixelCap = featured ? 1000 : 320
            if let cached = NewsStoryImageCache.shared.cached(for: url, maxPixel: pixelCap) {
                loadedURL = url
                loadedImage = cached
                return
            }
            loadedImage = nil
            loadedURL = url
            let img = await NewsStoryImageCache.shared.load(url: url, maxPixel: pixelCap)
            guard !Task.isCancelled, article.imageURL == url else { return }
            loadedImage = img
        }
    }

    private var displayedImage: CGImage? {
        guard let url = article.imageURL else { return nil }
        if loadedURL == url, let loadedImage { return loadedImage }
        return NewsStoryImageCache.shared.cached(for: url, maxPixel: featured ? 1000 : 320)
    }
}
