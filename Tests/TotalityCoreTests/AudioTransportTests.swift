import Foundation
import Testing
import TotalityCore

@MainActor
struct AudioTransportTests {
    @Test func handoffReclaimAndRelease() {
        let transport = AudioTransportCoordinator()
        let book = NowPlayingSummary(module: .reader, title: "Persuasion", badge: .readerListen, isPlaying: true)
        let song = NowPlayingSummary(module: .player, title: "Clair de Lune", badge: .uploaded, isPlaying: true)
        var pauses: [ModuleID] = []
        transport.registerPauseHandler(for: .reader) {
            pauses.append(.reader)
            transport.updateSummary(book)
            transport.releaseFocus(for: .reader)
        }
        transport.registerPauseHandler(for: .player) { pauses.append(.player) }

        transport.claimFocus(for: .reader, summary: book)
        transport.claimFocus(for: .reader)
        #expect(transport.summary == book)
        #expect(pauses.isEmpty)
        transport.claimFocus(for: .player)
        #expect(transport.activeModule == .player)
        #expect(transport.summary == nil)
        transport.updateSummary(song)
        transport.updateSummary(book)
        transport.releaseFocus(for: .reader)
        #expect(transport.summary == song)

        transport.claimFocus(for: .reader, summary: book)
        #expect(pauses == [.reader, .player])
        #expect(transport.summary == book)
        transport.releaseFocus(for: .reader)
        transport.updateSummary(book)
        #expect(transport.activeModule == nil)
        #expect(transport.summary == nil)
    }

    @Test func actionsUseOnlyTheActivePlayersCapabilities() {
        let transport = AudioTransportCoordinator()
        let id = UUID()
        let book = NowPlayingSummary(
            module: .reader, title: "Persuasion", badge: .readerListen, isPlaying: false,
            itemID: id, canSkipForward: true
        )
        let commands: [AudioTransportCoordinator.Action] = [.togglePlayPause, .skipForward, .skipBackward, .stop]
        var performed: [AudioTransportCoordinator.Action] = []
        for action in commands {
            transport.register(action, for: .reader) { performed.append(action) }
        }

        transport.claimFocus(for: .reader, summary: book)
        for action in commands { transport.perform(action) }
        #expect(performed == [.togglePlayPause, .skipForward, .stop])
        var opened: UUID?
        transport.openActiveItem { opened = $0.itemID }
        #expect(opened == id)

        transport.claimFocus(for: .player)
        transport.perform(.togglePlayPause)
        transport.openActiveItem { _ in Issue.record("Opened an item without a summary") }
        #expect(performed.count == 3)
        transport.releaseFocus(for: .player)
    }
}
