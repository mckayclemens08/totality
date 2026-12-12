import Testing
@testable import TotalityMessages

@Suite("Clearing alerts for read chats")
struct ReadAlertTests {
    @Test("A message alert names its chat, even when the room ID has dots and colons")
    func chatOfAlert() {
        #expect(MessagesNotifications.chat(ofAlert: "totality.messages.!abc.def:usetotality.com.1796000000000")
            == "!abc.def:usetotality.com")
        #expect(MessagesNotifications.chat(ofAlert: "totality.messages.!room:usetotality.com.5") == "!room:usetotality.com")
    }

    @Test("Requests, other modules and odd identifiers are left alone")
    func othersLeftAlone() {
        #expect(MessagesNotifications.chat(ofAlert: "totality.messages.request.!room:usetotality.com") == nil)
        #expect(MessagesNotifications.chat(ofAlert: "totality.mail.!room:usetotality.com.5") == nil)
        #expect(MessagesNotifications.chat(ofAlert: "totality.messages.!room:usetotality.com.later") == nil)
        #expect(MessagesNotifications.chat(ofAlert: "totality.messages.5") == nil)
    }
}
