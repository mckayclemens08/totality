import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TotalityUI

@Suite("Downsampled images")
struct DownsampledImageTests {
    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test("A big photo decodes at the capped size, keeping its shape")
    func capsTheLongSide() throws {
        let image = try #require(DownsampledImageCache.decode(try png(width: 4000, height: 3000), maxPixels: 512))
        #expect(image.width == 512)
        #expect(image.height == 384)
    }

    @Test("Bytes that aren't a photo give nothing")
    func notAPhoto() {
        #expect(DownsampledImageCache.decode(Data("not an image".utf8), maxPixels: 512) == nil)
    }

    @Test("A decoded photo is found again by the same bytes")
    func cached() throws {
        let data = try png(width: 64, height: 64)
        let key = DownsampledImageCache.Key(data: data, maxPixels: 512)
        let image = try #require(DownsampledImageCache.decode(data, maxPixels: 512))
        DownsampledImageCache.shared.store(image, for: key)
        #expect(DownsampledImageCache.shared.image(for: DownsampledImageCache.Key(data: data, maxPixels: 512)) != nil)
    }
}
