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

    @Test func commandArgumentsKeepCaseAndSpacing() {
        for command in ComposerSlashCommand.allCases {
            let draft = "  \(command.rawValue.uppercased())\tTrail  Crew "
            #expect(ComposerSlashCommand.parse(draft)?.arguments(in: draft) == "Trail  Crew")
        }
        #expect(ChannelCommand.parse("/mute") == .mute)
        #expect(ChannelCommand.parse("/unmute") == .unmute)
    }

    @Test func offlineSendCanBeCancelledAfterClosingTheChat() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = FakeService(account: "crew", user: "priya", chats: [])
        service.initialConnection = .offline
        service.composerStore = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        let model = MessagesModel(account: { "crew" }, connector: { _ in service })
        await model.connect()
        await Task.yield()
        let chat = try await model.open("!chat")
        chat.draft = "Meet at the trailhead"
        #expect(await chat.send())
        chat.close()
        let item = try #require(model.outboxItems.first)
        #expect(item.canCancel && item.state == .waiting)
        #expect(service.openedChannels.first?.sent.isEmpty == true)
        await model.cancelOutbox(item.id)
        #expect(model.outboxItems.isEmpty)
        let reopened = try await model.open("!chat")
        #expect(reopened.draft == "Meet at the trailhead")
    }

    @Test func queuedTextSurvivesRestartAndHandsOffOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        let first = FakeService(account: "crew", user: "priya", chats: [])
        first.initialConnection = .offline
        first.composerStore = store
        let offline = MessagesModel(account: { "crew" }, connector: { _ in first })
        await offline.connect()
        await Task.yield()
        let chat = try await offline.open("!chat")
        chat.draft = "Bring the trail map"
        #expect(await chat.send())
        let item = try #require(offline.outboxItems.first)
        let second = FakeService(account: "crew", user: "priya", chats: [])
        second.composerStore = store
        let online = MessagesModel(account: { "crew" }, connector: { _ in second })
        await online.connect()
        for _ in 0..<100 where second.openedChannels.first?.sent.isEmpty != false { await Task.yield() }
        await online.cancelOutbox(item.id)
        await online.drainPosts()
        #expect(online.outboxItems.isEmpty)
        #expect(second.openedChannels.flatMap { $0.sent } == ["Bring the trail map"])
        #expect(try store.read("outbox") == nil)
    }

    @Test func outboxCancelCutoffBlocksServerInFlightPosts() {
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: false, canDelete: true) == true)
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: true, canDelete: true) == false)
        #expect(MessagesModel.canCancelQueued(state: .failed, onServer: false, canDelete: true) == true)
        #expect(MessagesModel.canCancelQueued(state: .failed, onServer: true, canDelete: true) == false)
        #expect(MessagesModel.canCancelQueued(state: .waiting, onServer: false, canDelete: false) == false)
    }
}
