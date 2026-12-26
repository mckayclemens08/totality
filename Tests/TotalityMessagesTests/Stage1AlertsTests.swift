import Foundation
import Testing
@testable import TotalityCore
@testable import TotalityMessages

@Suite("Stage 1 message alerts")
struct Stage1AlertsTests {
    @Test("MessagesPushWords preserves eventID, threadID and callID (alerts-check cause 1)")
    func messagesPushPreservesIDs() {
        let note = MessagesPushWords.note(
            .text("hello"), sender: "@a:usetotality.com", senderName: "Alice",
            roomID: "!room:usetotality.com", roomName: "Alice", isDirect: true,
            ownUserID: "@me:usetotality.com", date: Date(), eventID: "$evt123", threadID: "$thr1"
        )
        #expect(note.target.event == "$evt123")
        #expect(note.target.thread == "$thr1")

        let callUUID = UUID()
        let missed = MessagesPushWords.missedCall(from: "Alice", room: "!room:usetotality.com", call: callUUID, date: Date())
        #expect(missed.target.kind == "call")
        #expect(missed.target.call == callUUID.uuidString.lowercased())
    }

    @Test("Locally collected MessagesNotifications preserve eventID and threadID from ChatSummary (Codex #6)")
    @MainActor
    func localNotesPreserveExactIDs() {
        let now = Date()
        let chat = ChatSummary(
            id: "!room:usetotality.com", title: "Book club",
            lastMessage: "See you at 7", lastActivity: now, unread: 1, isGroup: true,
            lastSender: "@alice:usetotality.com", mentions: 0,
            lastEventID: "$evLocal1", lastThreadID: "$thrLocal1"
        )
        let notes = MessagesNotifications.notes(chats: [chat], requests: [], since: now.addingTimeInterval(-60), now: now)
        #expect(notes.first?.target.event == "$evLocal1")
        #expect(notes.first?.target.thread == "$thrLocal1")
    }
}
