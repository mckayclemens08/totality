#if DEBUG
import Foundation
import TotalityCore

extension GroupsModel {
    /// Seeds the approved mockup's `Trail Crew` pill (badge 2) and `Wasatch Book Club` invite card in memory only.
    public func applyDebugSample() {
        let channel = GroupChannel(room: "!sample-ch1:totality.app", name: "general", order: 0)
        let sampleGroup = Group(
            room: "!sample-trail-crew:totality.app",
            name: "Trail Crew",
            template: .club,
            showStatus: false,
            channels: [channel],
            members: []
        )
        groups = [sampleGroup]
        verified.insert(Self.pair(sampleGroup.room, channel))
        unread[channel.room] = 2
        let now = Date()
        let invite = SharedRoomInvite(
            room: "!sample-book-club:totality.app",
            inviter: "priya",
            date: now
        )
        let linkInvite = PersistedJoinRequest(
            id: "sample-join-request",
            linkId: "sample-link",
            groupRoomId: invite.room,
            code: Data(),
            authHash: Data(),
            challenge: "sample",
            proofDeadlineSec: Int64(now.timeIntervalSince1970) + 3_600,
            status: "invited",
            receipt: nil,
            senderMxid: nil,
            groupInviteEventId: nil,
            groupName: "Wasatch Book Club",
            creatorHandle: "priya",
            createdAt: now,
            expiresAt: now.addingTimeInterval(3_600),
            joinsByItself: true
        )
        invites = [invite]
        confirmedInvites = [invite]
        verifiedLinkInvites = [invite: linkInvite]
        phase = .ready
    }
}
#endif
