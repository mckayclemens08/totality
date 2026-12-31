import Testing
@testable import TotalityGroups

@MainActor
struct ChannelMenuTests {
    @Test func ownerHoldsEveryChannelAction() {
        #expect(GroupView.channelActions(canMute: true, canRename: true, manages: true, owner: true)
            == [.mute, .rename, .whoCanSee, .readOnly, .delete])
    }

    @Test func adminCannotDelete() {
        #expect(!GroupView.channelActions(canMute: true, canRename: true, manages: true, owner: false).contains(.delete))
    }

    @Test func memberOnlyMutes() {
        #expect(GroupView.channelActions(canMute: true, canRename: false, manages: false, owner: false) == [.mute])
        #expect(GroupView.channelActions(canMute: false, canRename: false, manages: false, owner: false).isEmpty)
    }
}

@MainActor
struct EarlierMessagesMenuTests {
    @Test func membersKeepEarlierMessages() {
        #expect(GroupView.channelActions(hasEarlier: true, canMute: false, canRename: false, manages: false, owner: false) == [.earlier])
    }
}
