import Foundation
import Testing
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
}
