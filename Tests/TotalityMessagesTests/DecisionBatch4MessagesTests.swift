import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@MainActor
@Suite("Slash commands (A5) and outbox cancel cutoff (A8)")
struct DecisionBatch4MessagesTests {
    @Test func slashCommandsMatchOnlyApprovedExistingCommands() {
        #expect(ComposerSlashCommand.allCases.map(\.rawValue) == ["/event", "/task", "/doc", "/ask"])
        #expect(ComposerSlashCommand.suggestions(for: "/") == ComposerSlashCommand.allCases)
        #expect(ComposerSlashCommand.suggestions(for: "/a") == [.ask])
        #expect(ComposerSlashCommand.suggestions(for: "/e") == [.event])
        #expect(ComposerSlashCommand.suggestions(for: "hello").isEmpty)
        #expect(ComposerSlashCommand.suggestions(for: "/unknown").isEmpty)
        #expect(ComposerSlashCommand.parse("/ask what changed?") == .ask)
        #expect(ComposerSlashCommand.parse("/event ") == .event)
        #expect(ComposerSlashCommand.parse("/asking") == nil)
    }

    @Test func outboxCancelCutoffBlocksServerInFlightPosts() {
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: false, canDelete: true) == true)
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: true, canDelete: true) == false)
        #expect(MessagesModel.canCancelQueued(state: .failed, onServer: false, canDelete: true) == true)
        #expect(MessagesModel.canCancelQueued(state: .failed, onServer: true, canDelete: true) == false)
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: false, canDelete: false) == false)
    }
}
