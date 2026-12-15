import Foundation
import Testing
@testable import TotalityMusic

@Suite struct SpotifyConnectTests {
    @Test func phoneComesBeforeSpeakersAndRestrictedOnesAreSkipped() {
        let devices = [
            SpotifyDevice(id: "a", name: "Kitchen", type: "Speaker", isActive: true, isRestricted: false),
            SpotifyDevice(id: "b", name: "iPhone", type: "Smartphone", isActive: false, isRestricted: false),
            SpotifyDevice(id: "c", name: "TV", type: "TV", isActive: false, isRestricted: true),
        ]
        #expect(MusicProviderManager.ranked(devices).map(\.id) == ["b", "a"])
    }

    @Test func readsWhatSpotifyIsPlaying() throws {
        let json = """
        {"is_playing":true,"progress_ms":61000,"device":{"id":"dev1"},"context":{"uri":"spotify:playlist:abc"},
         "actions":{"disallows":{"skipping_prev":true}},
         "item":{"uri":"spotify:track:abc","name":"Funeral","duration_ms":231000,
                 "artists":[{"name":"Phoebe Bridgers"}],
                 "album":{"name":"Stranger in the Alps","images":[{"url":"https://i.scdn.co/image/x"}]}}}
        """
        let state = try #require(MusicProviderManager.playbackState(from: Data(json.utf8)))
        #expect(state.track?.title == "Funeral")
        #expect(state.track?.artists == "Phoebe Bridgers")
        #expect(state.isPlaying && state.position == 61 && state.duration == 231)
        #expect(state.deviceID == "dev1" && !state.canPrevious && state.canNext)
        #expect(state.contextURI == "spotify:playlist:abc")
    }

    @Test func premiumAndScopeProblemsSayWhatToDo() {
        let premium = Data(#"{"error":{"status":403,"message":"Player command failed: Premium required","reason":"PREMIUM_REQUIRED"}}"#.utf8)
        #expect(MusicProviderManager.spotifyConnectForbidden(premium).contains("Premium"))
        let scope = Data(#"{"error":{"status":403,"message":"Insufficient client scope"}}"#.utf8)
        #expect(MusicProviderManager.spotifyConnectForbidden(scope).contains("Reconnect"))
    }
}
