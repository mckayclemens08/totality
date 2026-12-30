import Foundation
import Testing
@testable import TotalityMessages

@Suite struct MessageEditTests {
    @Test func onlyOriginalSenderRoomTypeAndTargetApply() {
        let original = #"{"event_id":"$one","sender":"@ana:home","type":"m.room.message","content":{"msgtype":"m.text","body":"At 11"}}"#
        let edit = #"{"event_id":"$rev","origin_server_ts":10,"room_id":"!print","sender":"@ana:home","type":"m.room.message","content":{"msgtype":"m.text","body":"* At noon","m.relates_to":{"rel_type":"m.replace","event_id":"$one"},"m.new_content":{"msgtype":"m.text","body":"At noon"}}}"#
        func resolve(_ json: String) -> (text: String, edited: Bool)? {
            MatrixTextEdit.body(original: original, replacements: [json], room: "!print", event: "$one", sender: "@ana:home")
        }
        #expect(resolve(edit)?.text == "At noon")
        #expect(resolve(edit)?.edited == true)
        for (from, to) in [("@ana:home", "@ana:elsewhere"), ("!print", "!other"), ("$one", "$two"),
                           ("m.replace", "m.thread"), ("m.text", "m.notice"), ("m.new_content", "other")] {
            let result = resolve(edit.replacingOccurrences(of: from, with: to))
            #expect(result?.text == "At 11" && result?.edited == false)
        }
    }

    @Test func orderedHistoryAndCleanupSurviveRestart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let key = Data(repeating: 7, count: 32)
        let target = MatrixEditStore.Target("!room", "$one")
        let original = #"{"event_id":"$one","sender":"@ana","type":"m.room.message","content":{"msgtype":"m.text","body":"At 11"}}"#
        func revision(_ id: String, _ time: Int) -> String {
            #"{"event_id":"$\#(id)","origin_server_ts":\#(time),"sender":"@ana","type":"m.room.message","content":{"msgtype":"m.text","m.relates_to":{"rel_type":"m.replace","event_id":"$one"},"m.new_content":{"msgtype":"m.text","body":"Meet at \#(id)"}}}"#
        }
        let store = try MatrixEditStore(file: file, storeKey: key)
        let expired = MatrixEditStore.Target("!room", "$expired")
        store.remove(expired, own: true, expired: true)
        let resumed = try MatrixEditStore(file: file, storeKey: key)
        #expect(resumed.pending[expired] == ["$expired"])
        store.finish(expired, attempted: ["$expired"], failed: [], fetched: true)
        let invalid = revision("D", 30).replacingOccurrences(of: #""m.new_content":{"msgtype":"m.text""#, with: #""m.new_content":{"msgtype":"m.notice""#)
        for raw in [invalid, revision("B", 20), revision("A", 20), revision("C", 10)] {
            store.record(raw, room: target.room, own: true)
        }
        #expect(store.resolve(target, original: original, sender: "@ana")?.text == "Meet at B")
        let nested = revision("one", 1).replacingOccurrences(of: #""m.new_content":"#, with: #""body":"nested","m.new_content":"#)
        #expect(store.resolve(target, original: nested, sender: "@ana") == nil)
        let sealed = try Data(contentsOf: file)
        #expect(sealed.range(of: Data("Meet at B".utf8)) == nil)
        let reopened = try MatrixEditStore(file: file, storeKey: key)
        #expect(reopened.resolve(target, original: original, sender: "@ana")?.text == "Meet at B")
        reopened.remove(.init("!room", "$B"), own: false)
        #expect(reopened.resolve(target, original: original, sender: "@ana")?.text == "Meet at A")
        reopened.remove(target, own: true)
        reopened.finish(target, attempted: ["$A", "$C", "$D"], failed: ["$A"], fetched: false)
        let retry = try MatrixEditStore(file: file, storeKey: key)
        #expect(retry.pending[target] == ["$A"])
        retry.finish(target, attempted: ["$A"], failed: [], fetched: false)
        #expect(retry.pending[target] != nil)
        retry.finish(target, attempted: [], failed: [], fetched: true)
        #expect(retry.pending.isEmpty)
        retry.record(revision("late", 40), room: "!room", own: true)
        // A deleted edit is still known to have been one, after a restart too, so it never gets a row.
        #expect(try MatrixEditStore(file: file, storeKey: key).wasEdit(.init("!room", "$A")))
        #expect(!retry.wasEdit(target))
        #expect(retry.pending[target] == ["$late"])
        #expect(retry.resolve(target, original: original, sender: "@ana") == nil)

        // A relation nested in the new content is ignored, per the Matrix spec.
        let other = MatrixEditStore.Target("!room", "$two")
        let second = original.replacingOccurrences(of: "$one", with: "$two")
        let nestedEdit = revision("N", 50).replacingOccurrences(of: "$one", with: "$two")
            .replacingOccurrences(of: #""m.new_content":{"msgtype":"m.text""#, with: #""m.new_content":{"m.relates_to":{"rel_type":"m.thread"},"msgtype":"m.text""#)
        retry.record(nestedEdit, room: "!room", own: true)
        #expect(retry.resolve(other, original: second, sender: "@ana")?.text == "Meet at N")
        // A moderator deleting your message still clears your own revisions.
        retry.remove(other, own: false)
        #expect(retry.pending[other] == ["$N"])
    }

    @Test func encryptedNotificationEnvelope() {
        let raw = #"{"type":"m.room.encrypted","content":{"ciphertext":"opaque","m.relates_to":{"rel_type":"m.replace","event_id":"$one"}}}"#
        #expect(MatrixTextEdit.isReplacement(Data(raw.utf8)))
        #expect(!MatrixTextEdit.isReplacement(Data(raw.replacingOccurrences(of: "m.replace", with: "m.thread").utf8)))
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
        let raw = #"{"event_id":"$two","sender":"@lee:home","type":"m.room.message","content":{"msgtype":"m.text","body":"> <@ana:home> At 11\n\nSee you there","m.relates_to":{"m.in_reply_to":{"event_id":"$one"}}}}"#
        let resolved = MatrixTextEdit.body(original: raw, replacements: [], room: "!room", event: "$two", sender: reply.sender)
        #expect(resolved?.text == "See you there")
        let missing = ChatTranscript.refreshQuotes([reply], all: [reply])
        #expect(missing.first?.replyTo?.text == "Original message unavailable")
        #expect(missing.first?.replyTo?.sender == "")
        let all = [source, reply]
        #expect(ChatTranscript.refreshQuotes(all, all: all).last?.replyTo?.text == "At noon")
        let state = DisappearingState(setting: .hour, since: time)
        let later = time.addingTimeInterval(3601)
        let visible = DisappearingRule.visible(all, state: state, now: later, viewedUpTo: nil)
        #expect(visible == [reply])
        #expect(ChatTranscript.refreshQuotes(visible, all: all).last?.replyTo == nil)
        #expect(DisappearingRule.due(all, state: state, now: later) == [source])
    }

    /// Item 7: with no connection and no saved timeline, a hit's own words still pass the same checks.
    @Test func aSavedHitIsCheckedWithoutItsTimeline() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try MatrixEditStore(file: file, storeKey: Data(repeating: 7, count: 32))
        let gate = MatrixEditStore.Target("!room", "$gate")
        func words(_ target: MatrixEditStore.Target, edited: Bool = false, sender: String = "@ana") -> String? {
            store.resolveSaved(target, body: "Gate code is 4417", sender: sender, isEdited: edited)
        }
        #expect(words(gate) == "Gate code is 4417")
        // Said to be edited, by an edit that never arrived here: not believed.
        #expect(words(gate, edited: true) == nil)
        let edit = #"{"event_id":"$rev","origin_server_ts":10,"sender":"@ana","type":"m.room.message","content":{"msgtype":"m.text","m.relates_to":{"rel_type":"m.replace","event_id":"$gate"},"m.new_content":{"msgtype":"m.text","body":"Gate code is 9020"}}}"#
        store.record(edit, room: "!room", own: false)
        #expect(words(gate) == "Gate code is 9020")
        #expect(words(gate, edited: true) == "Gate code is 9020")
        #expect(words(gate, sender: "@sam") == "Gate code is 4417")
        // The edit's own event isn't a message, and a deleted or expired message has no words.
        #expect(words(.init("!room", "$rev")) == nil)
        store.remove(gate, own: false, expired: true)
        #expect(words(gate) == nil)
    }
}
