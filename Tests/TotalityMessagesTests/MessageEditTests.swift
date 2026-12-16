import Foundation
import Testing
@testable import TotalityMessages

@Suite struct MessageEditTests {
    @Test func onlyOriginalSenderRoomTypeAndTargetApply() {
        let original = #"{"event_id":"$one","sender":"@ana:home","type":"m.room.message","content":{"msgtype":"m.text","body":"At 11"}}"#
        let edit = #"{"room_id":"!print","sender":"@ana:home","type":"m.room.message","content":{"msgtype":"m.text","body":"* At noon","m.relates_to":{"rel_type":"m.replace","event_id":"$one"},"m.new_content":{"msgtype":"m.text","body":"At noon"}}}"#
        func resolve(_ json: String) -> (text: String, edited: Bool)? {
            MatrixTextEdit.body(original: original, replacement: json, room: "!print", event: "$one", sender: "@ana:home")
        }
        #expect(resolve(edit)?.text == "At noon")
        #expect(resolve(edit)?.edited == true)
        for (from, to) in [("@ana:home", "@ana:elsewhere"), ("!print", "!other"), ("$one", "$two"),
                           ("m.replace", "m.thread"), ("m.text", "m.notice"), ("m.new_content", "other")] {
            let result = resolve(edit.replacingOccurrences(of: from, with: to))
            #expect(result?.text == "At 11" && result?.edited == false)
        }
    }

    @Test func menuRequiresSentDecryptedOwnText() {
        func eligible(own: Bool = true, decrypted: Bool = true, plain: Bool = true,
                      kind: ChatMessage.Kind = .text, state: ChatMessage.State = .sent, id: String? = "$one") -> Bool {
            ChatMessage(id: "one", sender: "@ana:home", body: "Print table", isOwn: own, time: .now,
                        state: state, decrypted: decrypted, kind: kind, matrixEventID: id, isPlainText: plain).canEdit
        }
        #expect(eligible())
        #expect(!eligible(own: false))
        #expect(!eligible(decrypted: false))
        #expect(!eligible(plain: false))
        #expect(!eligible(kind: .deleted))
        #expect(!eligible(kind: .photo(width: nil, height: nil)))
        #expect(!eligible(state: .sending))
        #expect(!eligible(id: nil))
    }

    @Test func quotesUseLatestBodyUntilOriginalExpires() {
        let time = Date.now
        let source = ChatMessage(id: "one", sender: "@ana:home", body: "At noon", isOwn: true,
                                 time: time, matrixEventID: "$one", isEdited: true)
        let reply = ChatMessage(id: "two", sender: "@lee:home", body: "See you there", isOwn: false,
                                time: time.addingTimeInterval(60),
                                replyTo: ReplyPreview(sender: source.sender, text: "At 11", eventID: "$one"))
        let all = [source, reply]
        #expect(ChatTranscript.refreshQuotes(all, all: all).last?.replyTo?.text == "At noon")
        let state = DisappearingState(setting: .hour, since: time)
        let later = time.addingTimeInterval(3601)
        let visible = DisappearingRule.visible(all, state: state, now: later, viewedUpTo: nil)
        #expect(visible == [reply])
        #expect(ChatTranscript.refreshQuotes(visible, all: all).last?.replyTo == nil)
        #expect(DisappearingRule.due(all, state: state, now: later) == [source])
    }
}
