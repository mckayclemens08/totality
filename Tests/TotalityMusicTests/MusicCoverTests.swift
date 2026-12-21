import Foundation
import ImageIO
import Testing
@testable import TotalityMusic

@Suite struct MusicCoverTests {
    @Test func boundedArtworkAndInvalidInput() async throws {
        let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        let cover = await MusicCoverDecoder.thumbnail(bytes as Data, pixels: 20)
        #expect(cover?.width == 20)
        #expect(cover?.height == 10)
        #expect(await MusicCoverDecoder.thumbnail(Data(), pixels: 20) == nil)
    }

    @MainActor @Test func nowPlayingArtworkCacheReusesAndClearsOnStop() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        let png = bytes as Data

        let player = MusicAudioPlayer()
        let first = try #require(player.nowPlayingArtwork(for: png))
        let second = try #require(player.nowPlayingArtwork(for: png))
        #expect(first === second)
        #expect(player.hasCachedNowPlayingArtwork)

        player.stop()
        #expect(!player.hasCachedNowPlayingArtwork)
        #expect(player.nowPlayingArtwork(for: nil) == nil)
    }
}
