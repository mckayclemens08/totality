import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

@MainActor
@Suite("Music playlists and sharing")
struct MusicPlaylistTests {
    @Test func renameReorderAndRemoveSurviveReloadAndKeepTheSongs() async throws {
        let store = MusicMemoryStore()
        let key = try ContentRootKey.generate()
        let vault = MusicVault(store: store, rootKey: key)
        let songs = ["a", "b", "c"].map { MusicTrack(title: $0, source: .youTubeMusic, sourceID: $0) }
        try await vault.saveCatalog(MusicCatalog(tracks: songs))
        let model = MusicModel(vault: vault)
        await model.load()
        await model.createPlaylist(name: "Drive", initialTrack: songs[0])
        let id = try #require(model.catalog.playlists.first?.id)
        await model.add(songs[1], to: id)
        await model.add(songs[2], to: id)

        await model.movePlaylistTracks(id, from: IndexSet(integer: 2), to: 0)
        await model.removeFromPlaylist(songs[1].id, playlist: id)
        await model.renamePlaylist(id, to: " Drive up ")

        let reopened = MusicModel(vault: MusicVault(store: store, rootKey: key))
        await reopened.load()
        let playlist = try #require(reopened.catalog.playlists.first)
        #expect(playlist.name == "Drive up")
        #expect(reopened.tracks(in: playlist).map(\.title) == ["c", "a"])
        #expect(reopened.catalog.tracks.count == 3)
    }

    @Test func aSharedSongCanBeFoundWithoutSpotify() throws {
        let item = MusicShareItem(id: UUID(), title: "Harbor Lights", artist: "Tidewater & Co", source: .spotify,
                                  url: try #require(URL(string: "https://open.spotify.com/track/abc")))
        #expect(item.otherServiceLinks.map(\.source) == [.appleMusic, .youTubeMusic])
        #expect(item.otherServiceLinks.first?.url.absoluteString == "https://music.apple.com/us/search?term=Harbor%20Lights%20Tidewater%20%26%20Co")
        #expect(item.shareText == "Harbor Lights — Tidewater & Co\nhttps://open.spotify.com/track/abc")
    }

    @Test func onlyOwnAudioHasSpeedAndAFullSpotifyIsSaid() {
        #expect(MusicSourceKind.allCases.filter(\.allowsSpeed) == [.upload, .openSubsonic])
        #expect(MusicProviderManager.spotifyCapacityMessage(Data("User not registered in the Developer Dashboard".utf8)) != nil)
        #expect(MusicProviderManager.spotifyCapacityMessage(Data("Premium required".utf8)) == nil)
    }
}
