import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only the current local book's thumbnail travels with the encrypted Home snapshot.
public struct ReaderHomeCover: Codable, Equatable, Sendable {
    let id: UUID
    let updatedAt: Date
    let png: Data

    init?(_ image: CGImage, item: ReaderItem) {
        guard item.isBook, !CoverThumbnails.isMostlyBlank(image),
              let data = CoverThumbnails.png(image) else { return nil }
        id = item.id
        updatedAt = item.updatedAt
        png = data
    }

    public var itemID: UUID { id }

    func matches(_ item: ReaderItem?) -> Bool {
        guard let item, item.isBook else { return false }
        return item.id == id && item.updatedAt == updatedAt
    }

    public func image() -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// Covers are generated from the local vault. The cache keeps only sealed PNGs and
/// negative results, and uses a process-local key. No thumbnail files are written.
actor CoverThumbnails {
    static let shared = CoverThumbnails()
    private static let pixels = 320
    private static let epubBudget = 12 * 1024 * 1024
    private static let capacity = 32

    private final class Entry {
        weak var vault: ReaderVault?
        let id: UUID
        let updatedAt: Date
        let sealed: Data?

        init(vault: ReaderVault, item: ReaderItem, sealed: Data?) {
            self.vault = vault
            id = item.id
            updatedAt = item.updatedAt
            self.sealed = sealed
        }
    }

    private let key = SymmetricKey(size: .bits256)
    private var entries: [Entry] = []

    /// `fallback` supplies the file when the vault holds none, such as a Drive file's kept copy.
    func image(for item: ReaderItem, in vault: ReaderVault,
               fallback: (@MainActor @Sendable () async -> ReaderFile?)? = nil) async -> CGImage? {
        guard item.isBook, !Task.isCancelled else { return nil }
        if let index = index(of: item, in: vault) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            guard let sealed = entry.sealed,
                  let box = try? AES.GCM.SealedBox(combined: sealed),
                  let png = try? AES.GCM.open(box, using: key),
                  let source = CGImageSourceCreateWithData(png as CFData, nil)
            else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        var found = try? await vault.file(of: item.id)
        if found == nil, let fallback { found = await fallback() }
        guard let file = found, !Task.isCancelled else { return nil }
        if index(of: item, in: vault) != nil {
            return await image(for: item, in: vault)
        }
        let raw = autoreleasepool { Self.extract(from: file, mime: item.mime) }
        // Mostly blank white pages (e.g. a text-heavy PDF cover) fall back to the drawn SceneArt card (Closing 14).
        let image = raw.flatMap { Self.isMostlyBlank($0) ? nil : $0 }
        let sealed = image.flatMap(Self.png).flatMap { try? AES.GCM.seal($0, using: key).combined }
        if image == nil || sealed != nil {
            entries.removeAll { $0.vault == nil }
            entries.append(Entry(vault: vault, item: item, sealed: sealed))
            if entries.count > Self.capacity { entries.removeFirst() }
        }
        return image
    }

    func homeCopy(_ image: CGImage, item: ReaderItem) -> ReaderHomeCover? {
        ReaderHomeCover(image, item: item)
    }

    private func index(of item: ReaderItem, in vault: ReaderVault) -> Int? {
        entries.firstIndex { $0.id == item.id && $0.updatedAt == item.updatedAt && $0.vault === vault }
    }

    static func extract(from source: any ByteSource, mime: String?) -> CGImage? {
        switch mime {
        case ReadableText.epubMime:
            return try? epubCover(source)
        case "application/pdf":
            guard let pdf = LargePDF(source), !pdf.isLocked else { return nil }
            let size = pdf.size(of: 0)
            let width = max(1, Int((CGFloat(pixels) * size.width / max(size.width, size.height)).rounded(.down)))
            return pdf.image(of: 0, pixelWidth: width)
        default:
            return nil
        }
    }

    private static func epubCover(_ source: any ByteSource) throws -> CGImage? {
        var archive = try ZipArchive(source, budget: epubBudget)
        let metadata = CoverPackage()
        guard let container = try archive.read("META-INF/container.xml") else { return nil }
        SafeXML.parse(container, with: metadata)
        guard let path = metadata.path, let opf = try archive.read(path) else { return nil }
        SafeXML.parse(opf, with: metadata)
        guard let href = metadata.coverHref ?? metadata.legacyID.flatMap({ metadata.images[$0] }),
              let bytes = try archive.read(BookReader.resolve(href, from: path)),
              let image = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(image, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// Returns true when at least 90% of sampled pixels are near-white or transparent,
    /// so blank document first pages fall back to a drawn cover scene instead of a white card.
    static func isMostlyBlank(_ image: CGImage) -> Bool {
        let side = 32
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels, width: side, height: side,
                  bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return false }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var blank = 0
        let total = side * side
        for i in 0..<total {
            let offset = i * 4
            let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
            if r >= 240 && g >= 240 && b >= 240 { blank += 1 }
        }
        return Double(blank) / Double(total) >= 0.90
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }

    private final class CoverPackage: NSObject, XMLParserDelegate {
        var path: String?
        var coverHref: String?
        var legacyID: String?
        var images: [String: String] = [:]

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            switch SafeXML.localName(name) {
            case "rootfile" where path == nil:
                path = attributes["full-path"]
            case "meta" where attributes["name"] == "cover":
                legacyID = attributes["content"]
            case "item":
                guard let type = attributes["media-type"], type.hasPrefix("image/"),
                      let href = attributes["href"]
                else { return }
                if let id = attributes["id"] { images[id] = href }
                if attributes["properties"]?.split(whereSeparator: \.isWhitespace).contains("cover-image") == true {
                    coverHref = href
                }
            default:
                break
            }
        }
    }
}
