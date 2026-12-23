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

    @MainActor @Test func nowPlayingArtworkCacheReusesAndClearsOnStop() async throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        let png = bytes as Data

        let player = MusicAudioPlayer()
        // The first ask starts the decode, off the main thread; it's there once that ends.
        #expect(player.nowPlayingArtwork(for: png) == nil)
        await player.artworkDecode?.value
        let first = try #require(player.nowPlayingArtwork(for: png))
        let second = try #require(player.nowPlayingArtwork(for: png))
        #expect(first === second)
        #expect(player.hasCachedNowPlayingArtwork)

        player.stop()
        #expect(!player.hasCachedNowPlayingArtwork)
        #expect(player.nowPlayingArtwork(for: nil) == nil)

        // A decode still running when playback stops leaves nothing behind.
        _ = player.nowPlayingArtwork(for: png)
        let late = player.artworkDecode
        player.stop()
        await late?.value
        #expect(!player.hasCachedNowPlayingArtwork)
    }

    @MainActor @Test func aPausedSpotifySongIsAskedAboutLessOften() {
        #expect(SpotifyPlayer.quietTurns(after: 0) == 1)
        #expect(SpotifyPlayer.quietTurns(after: 10) == 1)
        #expect(SpotifyPlayer.quietTurns(after: 11) == 5)
    }
}
