import Foundation
import Testing
@testable import TotalityGroups

@Suite("Members, invites and new group screens")
struct MembersScreenTests {
    @Test func theNewGroupChecklistTicksWhatExists() {
        var setup = GroupsModel.Setup(name: "Trail Crew", template: .club, showStatus: false)
        #expect(setup.steps.map(\.title) == ["Group and keys", "chat and events", "Docs and calendar"])
        #expect(!setup.steps.contains { $0.isDone })
        setup.room = "!a:x"
        setup.details = .confirmed
        setup.missing.removeAll { $0.kind == .text }
        #expect(setup.steps.map(\.isDone) == [true, true, false])
        setup.missing = []
        #expect(setup.steps.allSatisfy { $0.isDone })
    }

    @MainActor @Test func anInvitationLapsesAfterSevenDays() {
        let sent = Date(timeIntervalSince1970: 1_000_000)
        #expect(GroupsModel.lapseText(sentAt: sent, now: sent) == "Lapses in 7 days")
        #expect(GroupsModel.lapseText(sentAt: sent, now: sent + 6.5 * 86_400) == "Lapses in 1 day")
        #expect(GroupsModel.lapseText(sentAt: sent, now: sent + 7 * 86_400) == "Lapsed")
    }

    @Test func aRoleSaysOnlyWhatItAdds() {
        #expect(GroupCustomRole(name: "Lead", startingFrom: .admin, docDefault: .view).summary
            == "Can make channels, edit docs, and invite and remove people")
        #expect(GroupCustomRole(name: "Guest-like", startingFrom: .guest, docDefault: .view).summary == nil)
    }

    /// The preview of a role lists only what it could find, and never the admins' wiki.
    @MainActor @Test func seeingAsARoleShowsNoMoreThanItHas() {
        var role = GroupCustomRole(name: "Lead", startingFrom: .member, docDefault: .view)
        role.channelExceptions = ["!b:x": .noAccess, "!c:x": .read]
        let channels = [GroupChannel(room: "!a:x", name: "general", order: 0), GroupChannel(room: "!b:x", name: "hidden", order: 1),
                        GroupChannel(room: "!c:x", name: "news", order: 2)]
        let group = Group(room: "!g:x", name: "Trail Crew", template: .club, showStatus: false, channels: channels, members: [])
        #expect(RoleViewAsView.channels(for: role, in: group).map(\.name) == ["general", "news"])
        role.channels = .noAccess
        #expect(RoleViewAsView.channels(for: role, in: group).map(\.name) == ["news"])
    }

    @MainActor @Test func listsNameSomeoneByUsernameOnlyWithoutAName() {
        #expect(personName("sam", nil) == "@sam")
    }
}
