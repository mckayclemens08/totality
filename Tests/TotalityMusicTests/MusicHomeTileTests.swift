import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

@Suite("Music Home tile links (HOME-06)")
struct MusicHomeTileTests {
    @MainActor
    @Test func artworkAndTitleOpenTheDisplayedTrackAfterReordering() throws {
        let model = MusicModel(vault: MusicVault(store: MusicMemoryStore(), rootKey: try .generate()))
        let first = MusicTrack(title: "Harbor Lights", artist: "The Tidewater Band",
                               album: "Harbor Lights", source: .upload, sourceID: "harbor")
        let other = MusicTrack(title: "Harbor Lights", artist: "  ", album: "Live",
                               source: .upload, sourceID: "live")
        model.catalog.tracks = [first, other]
        let item = try #require(model.homeMusicItem)
        #expect(item.byline == first.artist)
        #expect(item.artKey == first.id.uuidString)
        model.catalog.tracks.reverse()
        #expect(model.homeMusicItem?.byline == other.source.displayName)
        model.openHomeMusic(item)
        #expect(model.takeRequestedPlayer()?.trackID == first.id)
        #expect(model.takeRequestedPlayer() == nil)

        let playing = MusicNowPlaying(title: first.title, subtitle: first.subtitle,
            sourceName: first.source.displayName, systemImage: first.source.systemImage,
            isPlaying: true, progress: 0, currentTime: 0, duration: 214, artworkURL: nil, isSpotify: false)
        let active = HomeMusicItem(track: first, playing: playing)
        #expect(active.byline == first.artist)
        #expect(active.artKey == item.artKey)
        #expect(active.playbackGlance?.lines == ["Playing: Harbor Lights · The Tidewater Band"])
        model.openHomeMusic(active)
        #expect(model.takeRequestedPlayer()?.nowPlaying == true)
    }

    @Test func streamedHomeTrackKeepsArtistAndPausedStateWithoutLocalArtwork() {
        let stream = SpotifyCurrentTrack(uri: "spotify:track:harbor", title: "Harbor Lights",
            artists: "The Tidewater Band", album: "Live", artwork: nil)
        let playing = MusicNowPlaying(title: stream.title, subtitle: stream.subtitle,
            sourceName: "Spotify", systemImage: "music.note", isPlaying: false,
            progress: 0, currentTime: 0, duration: 214, artworkURL: nil, isSpotify: true)
        let item = HomeMusicItem(spotify: stream, playing: playing)
        #expect(item.track == nil)
        #expect(item.artKey == stream.uri)
        #expect(item.byline == stream.artists)
        #expect(item.playbackGlance?.lines == ["Paused: Harbor Lights · The Tidewater Band"])
    }

    @MainActor
    @Test("requestOpenPlayer delivers exact track ID or active player request once")
    func requestOpenPlayerDeliversOnce() throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let model = MusicModel(vault: vault)
        let trackID = UUID()

        model.requestOpenPlayer(trackID: trackID)
        let first = model.takeRequestedPlayer()
        #expect(first?.trackID == trackID)
        #expect(first?.nowPlaying == false)
        #expect(model.takeRequestedPlayer() == nil)

        model.requestOpenPlayer(trackID: nil)
        let second = model.takeRequestedPlayer()
        #expect(second?.trackID == nil)
        #expect(second?.nowPlaying == true)
        #expect(model.takeRequestedPlayer() == nil)
    }
}
