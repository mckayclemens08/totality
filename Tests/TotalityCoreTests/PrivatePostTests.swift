import Testing
@testable import TotalityCore

@Suite struct PrivatePostTests {
    @Test func screensShowOnlyTheWords() {
        let body = PrivatePost.body("Update reply (Crew)\nAll done", group: "!crew:x", post: #"{"kind":"upReply"}"#)
        #expect(PrivatePost.words(body) == "Update reply (Crew)\nAll done")
        #expect(PrivatePost.post(in: body, group: "!crew:x") == #"{"kind":"upReply"}"#)
        #expect(PrivatePost.post(in: body, group: "!other:x") == nil)
    }

    @Test(arguments: ["Hello", "Hello\nTotality/1 is out", "Hello\nTotality/1 !crew:x {}\nmore", "Totality/1 !crew:x {}"])
    func ordinaryMessagesStayAsWritten(_ body: String) {
        #expect(PrivatePost.words(body) == body)
        #expect(!PrivatePost.isOne(body))
    }
}
