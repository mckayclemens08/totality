import Foundation
import Testing
import TotalityCore
import struct SwiftUI.PresentationDetent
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

@MainActor
@Suite struct MemberPresentationTests {
    #if DEBUG
    @Test func trailCrewAndInviteUseRealRows() async throws {
        let model = DebugGroupsPreview.makeModel()
        let group = try #require(model.groups.first)
        let people = group.members.filter { !$0.isInvited }
        #expect(people.map { personName($0.username, TrailFaces.shared) } ==
                ["Dana Whitfield", "Priya Nair", "Sam Okafor", "Leo Marsh", "Ana Reyes"])
        #expect(people.first?.role == .owner)
        #expect(RoleEditorView.names([people[2]], faces: TrailFaces.shared) == "Sam Okafor")
        #expect(firstName("priya", TrailFaces.shared) == "Priya")
        #expect(personName("river_guide", TrailFaces.shared) == "@river_guide")
        let inviting = DebugGroupsPreview.makeModel(inviting: true)
        let live = try #require(inviting.groups.first)
        #expect(inviting.inviteCandidates(for: live) == ["leo", "ana"])
        let links = try #require(inviting.activeInviteLinks[live.room])
        #expect(links.count == 1)
        #expect(await inviting.copyableURL(for: links[0]) != nil)
        inviting.activeInviteLinks[live.room]?[0].hasEnded = true
        #expect(await inviting.copyableURL(for: links[0]) == nil)
    }

    @Test func fixedJoinComesFromTheInvitersRole() throws {
        let model = DebugGroupsPreview.makeModel()
        model.signSample(as: "sam")
        let group = try #require(model.groups.first)
        let sheet = GroupInviteSheet(model: model, group: group) {}
        #expect(sheet.fixedJoin == "Member")
        let index = try #require(group.members.firstIndex { $0.username == "sam" })
        model.groups[0].members[index].customRole?.joinAs = .guest
        #expect(sheet.fixedJoin == "Guest")
        model.signSample(as: "ana")
        #expect(sheet.fixedJoin == nil)
        #expect(!model.canInvite(to: group))
    }
    #endif

    @Test func onlySuccessfulInvitesLeaveTheDraft() {
        var draft = InvitationDraft(typed: "@Leo", picked: ["ana", "leo"])
        draft.finish("ana", sent: true)
        draft.finish("leo", sent: false)
        #expect(draft.typed == "@Leo")
        #expect(draft.picked == ["leo"])
        draft.finish("leo", sent: true)
        #expect(draft.typed.isEmpty && draft.picked.isEmpty)
    }

    @Test func sheetsCanGrowToFullHeight() {
        for sheet in [GroupSheet.create, .join, .invite] {
            #expect(sheet.detents(expanded: false).count == 2)
            #expect(sheet.detents(expanded: true) == [.large])
        }
    }
}

@Suite struct JoiningActivityTests {
    @Test func onlyManagersSeeValidatedRoomDecisions() throws {
        let lead = GroupCustomRole(name: "Trip lead", people: .invite)
        let posts: [(String, GroupPost)] = [
            ("dana", .group(name: "Trail Crew", template: .club, showStatus: false)),
            ("dana", .role(lead)),
            ("dana", .roleAssigned(lead.id, to: "sam")),
            ("ana", .memberInvited("forged")),
            ("sam", .memberInvited("leo")),
            ("ana", .memberInvited("leo")),
            ("dana", .memberAdded("leo", joinAs: .member, before: nil)),
            ("dana", .memberInvited("leo")),
            ("sam", .memberInvited("jo")),
            ("dana", .memberInvited("jo"))
        ]
        let levels = ["dana": 100, "priya": 75, "sam": 50, "ana": 10, "leo": 50]
        var events: [SharedRoomEvent] = [.roles(levels)]
        for (index, pair) in posts.enumerated() {
            events.append(.post(id: String(index), sender: pair.0, date: Date(timeIntervalSince1970: Double(index)),
                                body: try pair.1.encoded()))
        }
        let members = levels.map { SharedRoomMember(username: $0.key, level: $0.value) }
        let history = SharedRoomHistory(events: events, members: members, isEncrypted: true)
        for user in ["dana", "priya"] {
            let rows = JoinActivity.read(history, room: "!trail:x", viewer: user)
            #expect(rows.map(\.username) == ["jo", "jo", "leo", "leo"])
            #expect(rows.map(\.decision) == [.declined, .asked(by: "sam"), .admitted, .asked(by: "sam")])
        }
        for user in ["sam", "ana", "unknown"] {
            #expect(JoinActivity.read(history, room: "!trail:x", viewer: user).isEmpty)
        }
        events.append(.roles(["dana": 100, "priya": 50]))
        let demoted = SharedRoomHistory(events: events, members: members, isEncrypted: true)
        #expect(JoinActivity.read(demoted, room: "!trail:x", viewer: "priya").isEmpty)
    }
}

extension MemberPresentationTests {
    @Test func navigationAndInvitePrivacyWiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func view(_ name: String) throws -> String {
            try String(contentsOf: root.appending(path: "Sources/TotalityGroups/Views/\(name).swift"), encoding: .utf8)
        }
        let group = try view("GroupView")
        #expect(group.contains(".navigationDestination(isPresented: $showingPeople)"))
        #expect(group.contains(".navigationDestination(isPresented: $showingRoles)"))
        let members = try view("GroupMembersView")
        #expect(members.contains(".pushedHeader(\"People\")"))
        #expect(members.contains("Ask an admin first"))
        #expect(members.contains(".groupSheet(.invite"))
        #expect(try view("GroupRolesView").contains(".pushedHeader(\"Roles\")"))
        #expect(try view("NewGroupView").contains(".groupSheet(.create"))
        let join = try view("JoinGroupLinkSheet")
        #expect(join.contains(".groupSheet(.join"))
        // Stage 5 decision 28: a private link carries the group's name and who made it, sealed, so both are shown.
        // Nothing a link doesn't carry is shown before joining.
        #expect(join.contains(".groupName") && join.contains(".creatorHandle"))
        #expect(try view("GroupInviteCards").contains(".groupName"))
        #expect(!join.contains(".members") && !join.contains(".channels"))
        #expect(try !view("GroupAwareActivity").contains(".record("))
    }
}
