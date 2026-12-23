import Foundation
import Testing
@testable import TotalityMessages

/// The chat kit's timeline only passes on message types it knows. A note sent any other way is lost, which let
/// an open-once photo be opened again by leaving the chat, and kept a voice call from ringing.
@Test func aHiddenNoteTravelsAsAPlainNoticeWithItsContentsInOurFormat() throws {
    let event = OnceEvent(targetID: "$photo", kind: .opened, media: .photo, mediaSender: "@rowan:usetotality.com")
    let payload = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
    let json = try QuietNote.content(type: OnceEvent.messageType, payload: payload, words: event.words)
    let content = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
    #expect(content["msgtype"] == "m.notice")
    #expect(content["body"] == "Opened the photo")
    #expect(QuietNote.isOurs(try #require(content["format"])))
    let read = try JSONDecoder().decode(OnceEvent.self, from: Data(try #require(content["formatted_body"]).utf8))
    #expect(read == event)
    #expect(!QuietNote.isOurs("org.matrix.custom.html"))
}

@Test func hiddenNotesDontCountAsUnreadMessages() {
    // Newest last: a message, then "Opened" and "Replayed".
    #expect(QuietNote.quietUnread([false, true, true], unread: 2) == 2)
    #expect(QuietNote.quietUnread([true, false, true, false], unread: 3) == 1)
    #expect(QuietNote.quietUnread([true], unread: 4) == 1)
    #expect(QuietNote.quietUnread([true, true], unread: 0) == 0)
}
