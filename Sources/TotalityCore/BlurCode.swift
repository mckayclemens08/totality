import CoreGraphics
import Foundation
import ImageIO

/// A photo's blurry stand-in, shown until the photo arrives: one version byte, then the colours of a
/// 3 by 3 grid. It is made on the device from the decoded picture. A private photo's code is part of the
/// photo's private details, so it only ever travels sealed.
public enum BlurCode {
    private static let version: UInt8 = 1
    private static let grid = 3
    public static let length = 1 + grid * grid * 3
    private static let sample = 24
    private static let drawn = 32

    public static func make(_ picture: CGImage) -> Data? {
        var pixels = [UInt8](repeating: 0, count: sample * sample * 4)
        let made = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: sample, height: sample, bitsPerComponent: 8,
                                          bytesPerRow: sample * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(x: 0, y: 0, width: sample, height: sample))
            return true
        }
        guard made else { return nil }
        var code = Data([version])
        let cell = sample / grid
        for row in 0..<grid {
            for column in 0..<grid {
                var sum = [0, 0, 0]
                for y in row * cell..<(row + 1) * cell {
                    for x in column * cell..<(column + 1) * cell {
                        for channel in 0..<3 { sum[channel] += Int(pixels[(y * sample + x) * 4 + channel]) }
                    }
                }
                for channel in 0..<3 { code.append(UInt8(sum[channel] / (cell * cell))) }
            }
        }
        return code
    }

    /// From a photo's bytes, decoding only a tiny copy. Call it off the main thread.
    public static func make(data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: sample * 2,
        ]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return make(picture)
    }

    /// The soft picture a code stands for, or nil for anything that isn't a code.
    public static func image(_ code: Data?) -> CGImage? {
        guard let code, code.count == length, code.first == version else { return nil }
        let colors = [UInt8](code.dropFirst())
        var pixels = [UInt8](repeating: 255, count: drawn * drawn * 4)
        // Where a pixel falls between the middles of the grid's cells; past the outer middles it holds their colour.
        func place(_ index: Int) -> (low: Int, high: Int, part: Double) {
            let at = min(max((Double(index) + 0.5) / Double(drawn) * Double(grid) - 0.5, 0), Double(grid - 1))
            let low = Int(at)
            return (low, min(low + 1, grid - 1), at - Double(low))
        }
        for y in 0..<drawn {
            let row = place(y)
            for x in 0..<drawn {
                let column = place(x)
                for channel in 0..<3 {
                    func color(_ r: Int, _ c: Int) -> Double { Double(colors[(r * grid + c) * 3 + channel]) }
                    let top = color(row.low, column.low) * (1 - column.part) + color(row.low, column.high) * column.part
                    let bottom = color(row.high, column.low) * (1 - column.part) + color(row.high, column.high) * column.part
                    pixels[(y * drawn + x) * 4 + channel] = UInt8((top * (1 - row.part) + bottom * row.part).rounded())
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: drawn, height: drawn, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: drawn * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Codes made on this phone for photos posted before they carried one. Kept in Caches, which is never
/// backed up, under one fixed file name, and never sent anywhere.
public final class BlurShelf: @unchecked Sendable {
    public static let shared = BlurShelf(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("blur-shelf"))

    private static let most = 1500
    private let file: URL?
    private let lock = NSLock()
    private var codes: [String: Data]?

    public init(file: URL?) { self.file = file }

    private func loaded() -> [String: Data] {
        if let codes { return codes }
        let read = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) }
        codes = read ?? [:]
        return read ?? [:]
    }

    public func code(for key: String) -> Data? {
        lock.withLock { loaded()[key] }
    }

    public func keep(_ code: Data, for key: String) {
        lock.withLock {
            var all = loaded()
            guard all[key] != code else { return }
            if all.count >= Self.most, let old = all.keys.first { all[old] = nil }
            all[key] = code
            codes = all
            guard let file, let bytes = try? JSONEncoder().encode(all) else { return }
            #if os(iOS)
            try? bytes.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            #else
            try? bytes.write(to: file, options: .atomic)
            #endif
        }
    }
}
