import Foundation
import Testing
@testable import TotalityMessages

@Suite struct ChannelPinsTests {
    private let owner = "@ana:home"
    private let admin = "@jordan:home"

    private func replay(_ events: [ChannelPins.Event]) -> ChannelPins {
        ChannelPins(events: events, creators: [owner], manageLevel: 75, canManage: false)
    }

    private func change(_ sender: String, _ target: String, pinned: Bool = true) throws -> ChannelPins.Event {
        .change(sender: sender, body: try ChannelPins.body(target: target, pinned: pinned))
    }

    @Test func authorityAtEachAction() throws {
        let pins = try replay([
            change(admin, "$before"),
            .levels([admin: 50]), change(admin, "$member"),
            .levels([admin: 75]), change(admin, "$pickup"),
            .levels([admin: 50]), change(admin, "$pickup", pinned: false),
            change(admin, "$after"), change(owner, "$stock")
        ])
        #expect(pins.targets == ["$stock", "$pickup"])
        #expect(!pins.canManage)
    }

    @Test func newestFirstWithoutDuplicatesAndManagerUnpin() throws {
        let events: [ChannelPins.Event] = try [
            .levels([admin: 80]), change(owner, "$pickup"), change(admin, "$stock"), change(admin, "$pickup")
        ]
        #expect(replay(events).targets == ["$pickup", "$stock"])
        let unpin = try change(admin, "$pickup", pinned: false)
        #expect(replay(events + [unpin, unpin]).targets == ["$stock"])
    }

    @Test func concurrentChatPinsEvictOnceInServerOrder() throws {
        let changes = try [change(owner, "$a"), change(owner, "$b"), change(owner, "$c"),
                           change(admin, "$d"), change(owner, "$e"), change(admin, "$d", pinned: false)]
        let chat = ChannelPins(events: changes, creators: [], manageLevel: 0,
                               canManage: true, ordinaryChat: true)
        #expect(chat.targets == ["$e", "$c"])
        #expect(replay([.levels([admin: 75])] + changes).targets == ["$e", "$c", "$b", "$a"])
    }

    @Test func malformedChangesNeverTakeEffect() {
        let bodies = [#"{"v":2,"pin":"$stock"}"#, #"{"v":1,"pin":"$stock","unpin":"$pickup"}"#,
                      #"{"v":1,"pin":"local"}"#, #"{"pin":"$stock"}"#]
        #expect(replay(bodies.map { .change(sender: owner, body: $0) }).targets.isEmpty)
    }

    @Test func redactionAndExpiryRemoveTargets() throws {
        let pins = try replay([change(owner, "$pickup")])
        func message(_ kind: ChatMessage.Kind) -> ChatMessage {
            ChatMessage(id: "row", sender: admin, body: "Print pickup at 10:30", isOwn: false,
                        time: Date(), kind: kind, matrixEventID: "$pickup")
        }
        let live = message(.text)
        #expect(pins.visible(in: [live]) == [live])
        #expect(pins.visible(in: [message(.deleted)]).isEmpty)
        let expired = DisappearingRule.visible(
            [live], state: DisappearingState(setting: .hour, since: live.time),
            now: live.time.addingTimeInterval(3600), viewedUpTo: nil
        )
        #expect(pins.visible(in: expired).isEmpty)
    }

    @Test func controlTypeIsHiddenFromTranscriptAndPreviewEvenWithInvalidBody() {
        #expect(ChannelPins.isControl("app.totality.pin.v1"))
        #expect(!ChannelPins.isControl("m.text"))
        let raw = #"{"event_id":"$action","type":"m.room.message","sender":"@ana:home","content":{"msgtype":"app.totality.pin.v1","body":"broken","m.relates_to":{"rel_type":"m.replace","event_id":"$app.totality.pin.v1"}}}"#
        #expect(MatrixTextEdit.isReplacement(Data(raw.utf8)))
        #expect(MatrixTextEdit.body(original: raw, replacements: [], room: "!print", event: "$action", sender: owner) == nil)
    }
}
