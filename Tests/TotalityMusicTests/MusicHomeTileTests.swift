import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

@Suite("Music Home tile links (HOME-06)")
struct MusicHomeTileTests {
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
