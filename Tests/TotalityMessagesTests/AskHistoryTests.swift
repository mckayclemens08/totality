import Foundation
import Testing
import TotalityCore
@testable import TotalityMessages

@MainActor
struct AskHistoryTests {
    @Test func onlyOrdinaryReadableMessagesReachAsk() {
        let messages = (0..<20).map { index in
            ChatMessage(id: String(index), sender: "Mara", body: "Route \(index)", isOwn: false,
                        time: Date(), decrypted: index != 18, viewOnce: index == 19)
        }
        #expect(MessagesModel.askText(messages, unread: -1, unreadOnly: true).isEmpty)
        #expect(MessagesModel.askText(messages, unread: 0, unreadOnly: true).isEmpty)
        // Hidden unread items must not pull older read messages into the window.
        #expect(MessagesModel.askText(messages, unread: 2, unreadOnly: true).isEmpty)
        #expect(MessagesModel.askText(messages, unread: 3, unreadOnly: true).map(\.id) == ["17"])
        let recent = MessagesModel.askText(messages, unread: 15)
        #expect(recent.count == 15)
        #expect(recent.last?.id == "17")
        #expect(recent.allSatisfy { $0.decrypted && !$0.viewOnce })
    }

    @Test func askTextSkipsDeletedAndRoomLinkMessages() throws {
        let link = try #require(SharedRoomLink(kind: .doc, room: "!crew:usetotality.com", item: UUID()))
        let roomBody = ShareRequest(roomLink: link, title: "Hidden doc").messageText
        let messages = [
            ChatMessage(id: "ok", sender: "Mara", body: "Meet at 9?", isOwn: false, time: Date()),
            ChatMessage(id: "del", sender: "Mara", body: "Withdrawn", isOwn: false, time: Date(), kind: .deleted),
            ChatMessage(id: "room", sender: "Mara", body: roomBody, isOwn: false, time: Date()),
        ]
        #expect(MessagesModel.askText(messages, unread: 0).map(\.id) == ["ok"])
    }

    @Test func askPreviewSkipsRoomLinksAndOpenOnceChats() throws {
        let link = try #require(SharedRoomLink(kind: .doc, room: "!crew:usetotality.com", item: UUID()))
        let roomBody = ShareRequest(roomLink: link, title: "Hidden doc").messageText
        let plain = ChatSummary(id: "c1", title: "Mara", lastMessage: "See you at the trailhead", unread: 0)
        let shared = ChatSummary(id: "c2", title: "Crew", lastMessage: roomBody, unread: 0)
        let once = ChatSummary(id: "c3", title: "Mara", lastMessage: "Secret", unread: 0,
                               lastOnce: LastOncePreview(kind: .incomingNewPhoto, label: "New photo"))
        #expect(MessagesModel.askPreview(plain) == "See you at the trailhead")
        #expect(MessagesModel.askPreview(shared) == nil)
        #expect(MessagesModel.askPreview(once) == nil)
    }
}
