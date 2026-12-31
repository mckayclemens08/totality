import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
import UniformTypeIdentifiers
@testable import TotalityMusic

@Suite("MusicHomeCopy")
struct MusicHomeCopyTests {
    @Test("Saved Music copy preserves cached cover bytes and track ID")
    func coverAndTrackRoundTrip() throws {
        let trackID = UUID()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let copy = MusicHomeCopy(
            title: "Harbor Lights",
            byline: "The Tidewater Band",
            artKey: trackID.uuidString,
            sceneName: "dusk2",
            isPlaying: false,
            trackID: trackID,
            coverData: bytes
        )
        let decoded = try JSONDecoder().decode(MusicHomeCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded.title == "Harbor Lights")
        #expect(decoded.trackID == trackID)
        #expect(decoded.coverData == bytes)
    }

    @Test("Downsampling large cover artwork produces a compact thumbnail under 64 KB")
    func downsamplesLargeCoverArtwork() throws {
        let side = 600
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt64 = 0x1234_5678_9ABC_DEF0
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            pixels[idx] = UInt8((seed >> 16) & 0xFF)
            pixels[idx + 1] = UInt8((seed >> 24) & 0xFF)
            pixels[idx + 2] = UInt8((seed >> 32) & 0xFF)
            pixels[idx + 3] = 255
        }
        let ctx = try #require(CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(ctx.makeImage())
        let large = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(large, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        let largeData = large as Data
        #expect(largeData.count > 256_000)

        let thumb = try #require(MusicModel.downsampleCover(largeData, maxPixel: 200))
        #expect(!thumb.isEmpty)
        #expect(thumb.count < 64_000)
    }

    @MainActor
    @Test("requestPlayWhenReady uses a single playback owner without also setting requestedPlayerTrackID")
    func singlePlaybackOwnerWhenLoading() async {
        let model = MusicModel(vault: MusicVault(store: MusicMemoryStore(), rootKey: try! ContentRootKey.generate()))
        let trackID = UUID()
        model.requestPlayWhenReady(trackID)
        #expect(model.pendingPlayTrackID == trackID)
        #expect(model.requestedPlayerTrackID == nil)
        #expect(model.requestedNowPlaying == false)
        await model.close()
    }
}

@Suite("Player swipe")
struct PlayerSwipeTests {
    private let slider = CGRect(x: 0, y: 500, width: 400, height: 44)

    private func follows(_ width: CGFloat, _ height: CGFloat, y: CGFloat = 100, atTop: Bool = true) -> Bool {
        PlayerSwipe.follows(CGSize(width: width, height: height), from: CGPoint(x: 100, y: y), slider: slider, atTop: atTop)
    }

    @Test("Follows a downward drag from the top, anywhere but the time slider")
    func followsDownward() {
        #expect(follows(5, 30))
        #expect(!follows(30, 5))
        #expect(!follows(0, -30))
        #expect(!follows(0, 30, y: 520))
        #expect(!follows(0, 30, atTop: false))
    }

    @Test("Closes a quarter of the way down or on a flick, and springs back otherwise")
    func closes() {
        #expect(PlayerSwipe.closes(dragged: 220, predicted: 230, height: 800))
        #expect(PlayerSwipe.closes(dragged: 60, predicted: 500, height: 800))
        #expect(!PlayerSwipe.closes(dragged: 100, predicted: 200, height: 800))
        #expect(!PlayerSwipe.closes(dragged: -20, predicted: 500, height: 800))
    }
}
