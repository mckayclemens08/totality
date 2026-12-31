import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Group doc access screen")
struct DocAccessTests {
    private func snapshot(restricted: Bool, grants: GroupDocGrants? = nil, owner: Bool = true) -> GroupDocAccessSnapshot {
        GroupDocAccessSnapshot(
            doc: GroupDoc(room: "!doc", docKind: .reader, restricted: restricted, order: 0),
            restricted: restricted,
            roster: [
                GroupMember(username: "ana", role: .admin),
                GroupMember(username: "priya", role: .member),
                GroupMember(username: "sam", role: .member),
                GroupMember(username: "lee", role: .guest),
            ],
            grants: grants ?? GroupDocAccessSnapshot.inheritedGrants(docDefault: .comment),
            docDefault: .comment,
            callerIsOwner: owner
        )
    }

    @Test func stalledCheckEndsAndRetryCanShowTheList() async {
        let snapshot = snapshot(restricted: false)
        let result = await DocumentAccessView.check(timeout: .milliseconds(10)) {
            try await Task.sleep(for: .seconds(30))
            return snapshot
        }
        guard case .failed(let message) = result else { Issue.record("Still waiting for permissions"); return }
        #expect(!message.isEmpty)
        let retry = await DocumentAccessView.check { snapshot }
        #expect(retry == .ready(snapshot))
        let denied = await DocumentAccessView.check { throw SharedRoomError.notAllowed }
        guard case .failed = denied else { Issue.record("Denied access must fail closed"); return }
    }

    @Test func inheritedDocShowsGroupDefaults() {
        let s = snapshot(restricted: false)
        #expect(s.access(for: .admin) == .edit)
        #expect(s.access(for: .member) == .comment)
        #expect(s.access(for: .guest) == .noAccess)
        #expect(GroupDocAccessSnapshot.roles.allSatisfy { s.isGroupDefault($0) })
        #expect(s.overrides.isEmpty)
    }

    @Test func changingOneRoleKeepsTheOthers() {
        let s = snapshot(restricted: false, grants: GroupDocGrants())
        let next = s.setting(.view, for: .member)
        #expect(next.roleGrants[.member] == .view)
        #expect(next.roleGrants[.admin] == .edit)
        #expect(next.roleGrants[.guest] == .noAccess)
        #expect(next.userGrants.isEmpty)
    }

    @Test func personalLevelOverridesTheRoleAndRestoringFallsBack() throws {
        let s = snapshot(restricted: true)
        let priya = try #require(s.roster.first { $0.username == "priya" })
        let withOverride = snapshot(restricted: true, grants: s.setting(.view, for: priya))
        #expect(withOverride.override(for: priya) == .view)
        #expect(withOverride.grants.access(for: priya) == .view)
        #expect(withOverride.roleAccess(for: priya) == .comment)
        #expect(withOverride.overrides == [priya])
        #expect(!withOverride.addable.contains(priya))

        let restored = withOverride.removingOverride(for: priya)
        #expect(restored.userGrants["priya"] == nil)
        #expect(restored.access(for: priya) == .comment)
    }

    @Test func onlyTheOwnerChangesAdmins() {
        let admin = snapshot(restricted: false, owner: false)
        #expect(!admin.canChange(.admin))
        #expect(admin.canChange(.member))
        #expect(!admin.addable.contains { $0.role == .admin })
        let owner = snapshot(restricted: false)
        #expect(owner.canChange(.admin))
        #expect(!owner.canChange(.owner))
    }

    @Test func restrictedDocWithoutRoleGrantShowsWhatTheRoomEnforces() {
        let s = snapshot(restricted: true, grants: GroupDocGrants(userGrants: ["priya": .view]))
        #expect(s.access(for: .member) == .noAccess)
        #expect(s.access(for: .guest) == .noAccess)
        #expect(s.access(for: .admin) == .edit)
        let next = s.setting(.comment, for: .guest)
        #expect(next.roleGrants[.member] == .noAccess)
        #expect(next.userGrants["priya"] == .view)
    }

    @Test func roleChangeOnInheritedDocSetsEveryMembersLevel() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        for name in ["priya", "sam"] {
            #expect(await owner.invite(name, as: .member, to: try live(owner, room)))
            rooms.me = name
            try await rooms.accept(room)
            rooms.me = "mckay"
        }
        await owner.load()
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: try live(owner, room)))
        for name in ["priya", "sam"] {
            rooms.me = name
            try await rooms.accept(docRoom)
        }
        rooms.me = "mckay"
        await owner.load()
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let before = try await owner.docAccessSnapshot(doc, in: try live(owner, room))
        #expect(await owner.saveDocAccess(before.setting(.comment, for: .member), for: before, in: try live(owner, room)))
        #expect(rooms.rooms[docRoom]?.levels["priya"] == 25)
        #expect(rooms.rooms[docRoom]?.levels["sam"] == 25)
        let restricted = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        #expect(restricted.restricted)
        let after = try await owner.docAccessSnapshot(restricted, in: try live(owner, room))
        #expect(after.access(for: .member) == .comment)
        #expect(after.access(for: .admin) == .edit)
        #expect(after.roster.map(\.username) == ["priya", "sam"])
    }

    @Test func labelsMatchTheMockup() {
        #expect(GroupDocAccess.allCases.map(\.label) == ["No access", "View only", "Can comment", "Can edit"])
        #expect(GroupRole.member.pluralName == "Members")
    }

    @Test func personalLevelRestrictsInheritedDocAndRestoreBringsItBack() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader), .list: StubGroupDocHost(docKind: .list)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        for name in ["priya", "sam"] {
            #expect(await owner.invite(name, as: .member, to: try live(owner, room)))
            rooms.me = name
            try await rooms.accept(room)
            rooms.me = "mckay"
        }
        await owner.load()
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: try live(owner, room)))
        for name in ["priya", "sam"] {
            rooms.me = name
            try await rooms.accept(docRoom)
        }
        rooms.me = "mckay"
        await owner.load()
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })

        let before = try await owner.docAccessSnapshot(doc, in: try live(owner, room))
        #expect(!before.restricted)
        #expect(before.callerIsOwner)
        #expect(before.access(for: .member) == .edit)
        #expect(before.roster.map(\.username).sorted() == ["priya", "sam"])

        let sam = try #require(before.roster.first { $0.username == "sam" })
        #expect(await owner.saveDocAccess(before.setting(.noAccess, for: sam), for: before, in: try live(owner, room)))
        #expect(owner.group(room)?.docs.first { $0.room == docRoom }?.restricted == true)
        #expect(rooms.rooms[docRoom]?.joined.contains("sam") == false)
        #expect(rooms.rooms[docRoom]?.levels["priya"] == 50)

        let restrictedDoc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let after = try await owner.docAccessSnapshot(restrictedDoc, in: try live(owner, room))
        #expect(after.restricted)
        #expect(after.override(for: sam) == .noAccess)
        #expect(after.access(for: .member) == .edit)

        #expect(await owner.restoreGroupAccess(restrictedDoc, in: try live(owner, room)))
        #expect(owner.group(room)?.docs.first { $0.room == docRoom }?.restricted == false)
        let invitedBack = rooms.rooms[docRoom].map { $0.joined.contains("sam") || $0.invited.contains("sam") } ?? false
        #expect(invitedBack)
    }

    @Test func membersCantOpenTheAccessScreen() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try live(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: try live(owner, room)))

        rooms.me = "priya"
        try await rooms.accept(docRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        let memberGroup = try live(member, room)
        let doc = try #require(memberGroup.docs.first { $0.room == docRoom })
        #expect(!member.canManageAccess(of: doc, in: memberGroup, accessLevel: 50))
        await #expect(throws: SharedRoomError.notAllowed) {
            _ = try await member.docAccessSnapshot(doc, in: memberGroup)
        }
    }
}

private struct NoGroup: Error {}

@MainActor private func live(_ model: GroupsModel, _ room: String) throws -> Group {
    guard let group = model.group(room) else { throw NoGroup() }
    return group
}
