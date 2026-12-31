import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@MainActor
@Suite("Ask's approved messages")
struct AskMessageSendTests {
    private func connected(_ service: FakeService) async -> MessagesModel {
        let model = MessagesModel(account: { "crew" }, connector: { _ in service })
        await model.connect()
        for _ in 0..<100 where model.chats.isEmpty { await Task.yield() }
        return model
    }

    private func fake() -> FakeService {
        FakeService(account: "crew", user: "priya", chats: [ChatSummary(id: "!jules", title: "Jules")])
    }

    @Test func offlineItWaitsInTheOutboxLikeOneWrittenInTheChat() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = fake()
        service.initialConnection = .offline
        service.composerStore = ComposerStore(directory: directory, storeKey: Data(UUID().uuidString.utf8))
        let model = await connected(service)
        #expect(await model.sendForAsk("Leaving at 7", to: "!jules") == .queued)
        #expect(model.outboxItems.map(\.title) == ["Leaving at 7"])
        #expect(service.openedChannels.flatMap { $0.sent }.isEmpty)
    }

    @Test func anUnconfirmedDeliveryIsSaidAsMayHaveSent() async throws {
        let service = fake()
        service.onOpen = { $0.sendError = .deliveryUnknown }
        let model = await connected(service)
        #expect(await model.sendForAsk("Leaving at 7", to: "!jules") == .mayHaveSent)
        service.onOpen = nil
        #expect(await model.sendForAsk("Leaving at 7", to: "!jules") == .sent)
    }
}
