import Foundation
import Testing
@testable import TotalityMusic

@Suite struct BrokenSpotifyEntryTests {
    private func track(_ title: String, id: String = "spotify:track:4uLU6hMCjMI75M1A2tKUQC") -> MusicTrack {
        MusicTrack(title: title, artist: "", album: "", duration: 0, formatLabel: "Spotify", source: .spotify, sourceID: id)
    }

    @Test func blankOrInvisibleNamesAndMissingLinksAreBroken() {
        #expect(MusicModel.isBrokenSpotifyEntry(track("")))
        #expect(MusicModel.isBrokenSpotifyEntry(track("\u{200B}")))
        #expect(MusicModel.isBrokenSpotifyEntry(track(" \u{FEFF} ")))
        #expect(MusicModel.isBrokenSpotifyEntry(track("Funeral", id: "")))
        #expect(MusicModel.isBrokenSpotifyEntry(track("Funeral", id: "spotify:episode:abc")))
        #expect(!MusicModel.isBrokenSpotifyEntry(track("Funeral")))
    }
}
