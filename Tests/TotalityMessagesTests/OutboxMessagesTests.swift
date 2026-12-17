import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@MainActor
@Test func unsentMessagesStayListedAfterTheirChatClosesAndOnlyFailedOnesCancel() async {
    let account = "8b3c1f0e-2d4a-4c6b-9e8f-0a1b2c3d4e5f"
    let model = MessagesModel(account: { account }, connector: { _ in FakeService(account: account, user: "@mckay:usetotality.com", chats: []) })
    let now = Date()
    let failed = ChatMessage(id: "$failed", sender: "@mckay:usetotality.com", body: "On my way", isOwn: true, time: now,
                             state: .failed(canRetry: true))
    let sending = ChatMessage(id: "$sending", sender: "@mckay:usetotality.com", body: "Saturday route", isOwn: true, time: now,
                              state: .sending)
    let channel = FakeChannel()
    channel.startingMessages = [failed, sending]
    let chat = ChatModel(channel: channel, ownUserID: nil)
    await chat.start(markingRead: false)
    for _ in 0..<20 where chat.messages.count < 2 { await Task.yield() }
    model.follow(chat)
    // A second model for the same chat replaces the first, so nothing is listed twice.
    model.follow(chat)

    let items = model.outboxItems
    #expect(items.count == 2)
    let failedItem = items.first { $0.title == "On my way" }
    #expect(failedItem?.state == .failed)
    #expect(failedItem?.canRetry == true)
    #expect(failedItem?.canCancel == true)
    #expect(failedItem?.keepsDraft == true)
    let sendingItem = items.first { $0.title == "Saturday route" }
    #expect(sendingItem?.state == .waiting)
    #expect(sendingItem?.canCancel == false)

    chat.close()
    let parked = model.outboxItems
    #expect(parked.map(\.title).sorted() == ["On my way", "Saturday route"])
    #expect(parked.allSatisfy { !$0.canRetry && !$0.canCancel })
    #expect(model.reviewOutbox(parked[0].id))
    #expect(model.requestedChat == chat.chatID)
}
