import Foundation
import ImageIO
import Testing
import TotalityCore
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

#if DEBUG
/// The sample screens are made up: nothing in them may reach the saved library.
@MainActor
struct MusicSampleTests {
    private func vault() throws -> MusicVault {
        MusicVault(store: MusicMemoryStore(), rootKey: try ContentRootKey.generate())
    }

    @Test func everyRouteStaysInMemory() async throws {
        let vault = try vault()
        let model = MusicModel(vault: vault)
        await model.load()
        for route in ["music", "player", "mqueue", "playlists", "playlist", "liked", "music-search", "connections", "lock"] {
            model.applyDebugRoute(route, state: "sample")
            #expect(model.catalog.tracks.count == 5)
        }
        await model.toggleLike(model.catalog.tracks[1])
        await model.createPlaylist(name: "Made up")
        await model.reload()
        #expect(model.catalog.tracks.count == 5)
        let saved = try await vault.loadCatalog()
        #expect(saved.tracks.isEmpty && saved.playlists.isEmpty)
    }

    @Test func theSampleShowsMadeUpConnectionsOnly() throws {
        let model = MusicModel(vault: try vault())
        model.applyDebugRoute("connections", state: "sample")
        #expect(model.connections == MusicModel.sampleConnections)
        #expect(model.fileCounts.songs == 312 && model.fileCounts.synced == 40)
        #expect(model.songCount(from: .appleMusic) == 2104)
    }

    @Test func emptyAndLoadingSamplesHaveNoSongs() throws {
        let model = MusicModel(vault: try vault())
        model.applyDebugRoute(nil, state: "empty")
        #expect(model.catalog.tracks.isEmpty && model.phase == .ready)
        model.applyDebugRoute(nil, state: "loading")
        #expect(model.phase == .loading)
        model.applyDebugRoute(nil, state: "failed")
        #expect(model.sampleRefreshFailed && !model.catalog.tracks.isEmpty)
    }

    @Test func theSampleIsCompiledOutOfRelease() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/TotalityMusic/Model/MusicDebugSample.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(source.hasPrefix("#if DEBUG"))
        #expect(source.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"))
    }

    @Test func rowsUseTheSameCoverForAnAlbum() {
        let one = MusicTrack(title: "A", album: "Same", source: .upload, sourceID: "a")
        let two = MusicTrack(title: "B", album: "Same", source: .spotify, sourceID: "b")
        #expect(TrackArtwork.sceneName(for: one, name: "") == TrackArtwork.sceneName(for: two, name: ""))
    }

    @Test func weekTotalReadsInHoursAndMinutes() {
        #expect(MusicWeekTile.total(6 * 3600 + 12 * 60) == "6 hr 12 min")
        #expect(MusicWeekTile.total(0) == "0 min")
    }

    @Test func lockScreenSeekingStaysInsideTheSong() {
        #expect(MusicAudioPlayer.seekRatio(50, of: 200) == 0.25)
        #expect(MusicAudioPlayer.seekRatio(900, of: 200) == 1)
        #expect(MusicAudioPlayer.seekRatio(-4, of: 200) == 0)
        #expect(MusicAudioPlayer.seekRatio(10, of: 0) == nil)
    }

    @Test func onlyServiceSongsCanBeShared() {
        #expect(!MusicTrack(title: "A", source: .upload, sourceID: "a").canShare)
        let song = MusicTrack(title: "A", source: .spotify, sourceID: "spotify:track:abcdefghij")
        #expect(song.spotifyShareItem?.url.absoluteString == "https://open.spotify.com/track/abcdefghij")
    }
}
#endif
