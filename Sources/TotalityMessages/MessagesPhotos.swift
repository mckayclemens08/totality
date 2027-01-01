import CoreGraphics
import Foundation
import ImageIO
import TotalityCore
import UniformTypeIdentifiers

/// A photo ready to send: re-encoded on this device, with its small version for the chat.
public struct OutgoingPhoto: Sendable, Equatable {
    /// Kept in the encrypted image event so a later retention change can't make an old photo copyable.
    public static let copyableFilename = "totality-keep-photo.jpg"
    public static let restrictedFilename = "totality-disappearing-photo.jpg"
    public var disappearingAtSend = false

    public let data: Data
    public let thumbnail: Data
    public let width: Int
    public let height: Int
    public let thumbnailWidth: Int
    public let thumbnailHeight: Int
    /// Sent to be opened once: no small version goes with it, so nothing is left to look at again.
    public var viewOnce = false
    /// How long an open-once photo stays on screen, in seconds.
    public var onceSeconds: Int = ViewOnce.defaultDurationSeconds
    /// Optional caption sealed inside the encrypted message.
    public var caption: String? = nil
}

public enum PhotoPrep {
    /// The longest side of a sent photo, in pixels. Plenty for a phone screen, and quick to send.
    public static let longestSide = 2048
    public static let thumbnailSide = 480

    /// Turns whatever the camera or picker gave into a plain JPEG. Drawing it afresh drops everything
    /// but the pixels, so where and when it was taken, and the camera's details, never leave the device.
    public static func prepare(_ original: Data) throws -> OutgoingPhoto {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              CGImageSourceGetCount(source) > 0
        else { throw MessagesError.failed("That photo couldn't be opened.") }
        let (data, width, height) = try encode(source, side: longestSide, quality: 0.85)
        let (thumb, tw, th) = try encode(source, side: thumbnailSide, quality: 0.7)
        return OutgoingPhoto(data: data, thumbnail: thumb, width: width, height: height, thumbnailWidth: tw, thumbnailHeight: th)
    }

    /// A small copy to show on this device before it's sent.
    static func picture(_ data: Data, side: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { small($0, side: side) }
    }

    /// Its width over its height, read without opening it.
    static func ratio(_ data: Data) -> CGFloat? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? CGFloat, width > 0,
              let height = facts[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { return nil }
        return width / height
    }

    private static func small(_ source: CGImageSource, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ] as [CFString: Any] as CFDictionary)
    }

    static func encode(_ source: CGImageSource, side: Int, quality: Double) throws -> (Data, Int, Int) {
        guard let decoded = small(source, side: side) else {
            throw MessagesError.failed("That photo couldn't be opened.")
        }
        let image = flattened(decoded)
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MessagesError.failed("That photo couldn't be prepared.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MessagesError.failed("That photo couldn't be prepared.") }
        return (out as Data, image.width, image.height)
    }

    /// JPEG has no transparency: see-through pixels (a PNG sticker, a logo, a cut-out) would be written
    /// black. They're drawn over white first, so what arrives is what was sent.
    static func flattened(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage() ?? image
    }
}

/// A group photo, redrawn small and square-ish, with nothing but its pixels.
public struct GroupPhoto: Sendable, Equatable {
    public let data: Data
    public let width: Int
    public let height: Int

    public static let side = 512

    public static func prepare(_ original: Data) throws -> GroupPhoto {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw MessagesError.failed("That photo couldn't be opened.")
        }
        let (data, width, height) = try PhotoPrep.encode(source, side: side, quality: 0.8)
        return GroupPhoto(data: data, width: width, height: height)
    }

    /// Someone else's group photo, drawn afresh at a small size so nothing odd in it reaches the screen.
    static func small(_ downloaded: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(downloaded as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        return try? PhotoPrep.encode(source, side: 160, quality: 0.8).0
    }
}

/// Opened photos held in memory while a chat is open, a few at a time. (The SDK keeps its own copy in
/// the account's store, which is encrypted with the key in this device's Keychain.)
@MainActor
final class PhotoMemory {
    private var store: [String: Data] = [:]
    private(set) var pictures: [String: CGImage] = [:]

    func decode(_ data: Data, key: String) async -> CGImage? {
        guard store[key] == data else { return nil }
        if let picture = pictures[key] { return picture }
        let image = await Task.detached(priority: .userInitiated) {
            PhotoPrep.picture(data, side: PhotoPrep.thumbnailSide)
        }.value
        guard store[key] == data else { return nil }
        pictures[key] = image
        return image
    }

    private var order: [String] = []
    private let limit: Int

    init(limit: Int = 40) { self.limit = limit }

    subscript(key: String) -> Data? {
        get { store[key] }
        set {
            pictures[key] = nil
            order.removeAll { $0 == key }
            guard let newValue else { store[key] = nil; return }
            store[key] = newValue
            order.append(key)
            while order.count > limit { remove(order.removeFirst()) }
        }
    }

    func remove(_ key: String) {
        pictures[key] = nil
        store[key] = nil
        order.removeAll { $0 == key }
    }

    func removeAll() {
        pictures = [:]
        store = [:]
        order = []
    }
}

/// Matrix's optional image/video info travels inside the encrypted room message. Only
/// interpret our own versioned values. Other clients can omit the field entirely.
public struct ChatPreview: Sendable, Equatable {
    private static let prefix = "totality:"
    let blur: Data?
    let ratio: CGFloat?

    public static func field(thumbnail: Data, viewOnce: Bool) async -> String? {
        guard !viewOnce else { return nil }
        return await Task.detached(priority: .userInitiated) {
            BlurCode.make(data: thumbnail).map { prefix + $0.base64EncodedString() }
        }.value
    }

    public init(field: String?, width: UInt64?, height: UInt64?) {
        if let field, field.utf8.count == Self.prefix.utf8.count + ((BlurCode.length + 2) / 3) * 4,
           field.hasPrefix(Self.prefix), let code = Data(base64Encoded: String(field.dropFirst(Self.prefix.count))),
           code.count == BlurCode.length, code.first == 1 {
            blur = code
        } else {
            blur = nil
        }
        if let width, let height, width > 0, height > 0 {
            ratio = CGFloat(width) / CGFloat(height)
        } else {
            ratio = nil
        }
    }
}

extension ChatMessage {
    var mediaRatio: CGFloat {
        if let ratio = preview?.ratio { return ratio }
        if case .photo(let w?, let h?) = kind, w > 0, h > 0 { return CGFloat(w) / CGFloat(h) }
        return 4.0 / 3
    }
}
