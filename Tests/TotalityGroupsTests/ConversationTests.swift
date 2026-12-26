import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite struct ConversationTests {
    @Test func newChannelOpensOnlyOnceAfterVerification() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        var opened: [String] = []
        model.openChannel = { id, title in opened.append(id + title) }
        #expect(await model.addChannel("Proofs", to: group))
        let updated = try #require(model.group(room))
        let proofs = try #require(model.channels(of: updated).first { $0.name == "proofs" })
        #expect(await model.addChannel("proofs", to: updated) == false)
        rooms.unavailableReason = "Offline"
        await model.load()
        #expect(model.channelState(in: updated) == .failed)
        rooms.unavailableReason = nil
        await model.load()
        #expect(model.channelState(in: updated) == .ready)
        #expect(opened == [proofs.room + "#proofs"])
    }

    @Test func directInvitationVerifiesSenderAndRetriesBothJoinSteps() async throws {
        let rooms = FakeRooms()
        rooms.tellsInviteRole = true
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let text = try #require(group.channels.first { $0.kind == .text })
        #expect(await owner.invite("ana", as: .admin, to: group))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        rooms.inviters[room] = "sam"
        await model.load()
        let invite = try #require(model.invites.first)
        #expect(model.inviteRoles[invite] == nil)
        #expect(!model.confirmedInvites.contains(invite))
        #expect(model.groups.isEmpty)
        rooms.inviters[room] = nil
        await model.load()
        #expect(invite.inviter == "mckay")
        #expect(model.inviteRoles[invite] == .admin)
        var attempts = 0
        rooms.onAccept = { [weak model] id in
            #expect(model?.joining == invite)
            if id == room { attempts += 1 }
        }
        rooms.failAccept = [room]
        await model.accept(invite)
        #expect(model.failedJoins.contains(invite))
        #expect(model.joining == nil)
        #expect(model.groups.isEmpty)
        rooms.failAccept = [text.room]
        await model.accept(invite)
        #expect(model.pendingChannels.contains(invite))
        let joined = try #require(model.group(room))
        #expect(model.channelState(in: joined) == .failed)
        await model.decline(invite)
        #expect(rooms.membership(in: room) == .joined)
        rooms.failAccept = []
        await model.accept(invite)
        #expect(attempts == 2)
        #expect(model.invites.isEmpty)
        #expect(model.channelState(in: joined) == .ready)
        #expect(model.channels(of: joined).contains(text))
    }

    /// What the real server does: the role isn't in the invitation. This once left every invitation by username
    /// stuck on "Couldn’t verify this invitation".
    @Test(arguments: [GroupRole.member, .admin])
    func anInvitationWithoutItsRoleCanStillBeAccepted(role: GroupRole) async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("ana", as: role, to: group))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let invite = try #require(model.invites.first)
        #expect(model.inviteRoles[invite] == nil)
        #expect(model.confirmedInvites.contains(invite))
        await model.accept(invite)
        #expect(model.invites.isEmpty && model.failedJoins.isEmpty)
        let joined = try #require(model.group(room))
        #expect(model.ownRole(in: joined) == role)
    }

    /// Someone else's name on the invitation, or a room that isn't a group, is still refused.
    @Test func anInvitationFromSomeoneElseIsNeverAccepted() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("ana", as: .member, to: group))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let invite = try #require(model.invites.first)
        rooms.inviters[room] = "sam"
        await model.accept(invite)
        #expect(model.failedJoins.contains(invite))
        #expect(rooms.membership(in: room) == .invited)
    }

    @Test(arguments: [false, true])
    func lostJoinResponseAndIncompleteHistoryKeepRecoveryUntilVerified(delayedSync: Bool) async throws {
        let rooms = FakeRooms()
        rooms.tellsInviteRole = true
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("ana", as: .member, to: group))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let invite = try #require(model.invites.first)
        let complete = try #require(rooms.rooms[room]?.timeline)
        rooms.rooms[room]?.timeline.append(.unreadable(id: "listing", sender: "mckay", date: .now))
        if delayedSync { rooms.failAccept = [room] }
        else { rooms.throwAfterAccept = [room] }
        var attempts = 0
        rooms.onAccept = { if $0 == room { attempts += 1 } }
        await model.accept(invite)
        if delayedSync {
            #expect(model.failedJoins.contains(invite))
            rooms.rooms[room]?.invited.remove("ana")
            rooms.rooms[room]?.joined.insert("ana")
            await model.load()
        }
        #expect(model.group(room)?.hasUnreadable == true)
        #expect(model.pendingChannels.contains(invite))
        #expect(!model.failedJoins.contains(invite))
        rooms.rooms[room]?.timeline = complete
        rooms.unknownMembership = [room]
        await model.load()
        #expect(model.invites == [invite])
        #expect(model.inviteRoles[invite] == .member)
        rooms.unknownMembership = []
        await model.accept(invite)
        #expect(attempts == 1)
        #expect(model.invites.isEmpty)
        #expect(model.inviteRoles[invite] == nil)
    }

    /// Joining answers before the group's own posts get here, which once said it couldn't be finished.
    @Test func whatArrivesJustAfterJoiningIsWaitedFor() async throws {
        let rooms = FakeRooms()
        rooms.tellsInviteRole = true
        rooms.me = "mckay"
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .member, to: try #require(owner.group(room))))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        model.joinPause = .milliseconds(20)
        await model.load()
        let invite = try #require(model.invites.first)
        let complete = try #require(rooms.rooms[room]?.timeline)
        rooms.rooms[room]?.timeline = [.unreadable(id: "listing", sender: "mckay", date: .now)]
        rooms.onAccept = { [weak rooms] id in
            guard id == room else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                let since = rooms?.rooms[room]?.timeline.dropFirst() ?? []
                rooms?.rooms[room]?.timeline = complete + since
            }
        }
        await model.accept(invite)
        #expect(model.pendingChannels.isEmpty)
        #expect(model.invites.isEmpty)
        #expect(model.group(room)?.name == "Studio")
    }

    @Test func joinedGuestChannelsKeepSeparateInvitersAndRolesWhileBindingsAreUnreadable() async throws {
        let rooms = FakeRooms()
        rooms.tellsInviteRole = true
        var bindings: [String: [SharedRoomEvent]] = [:]
        for (name, role) in [("mckay", GroupRole.guest), ("sam", .admin)] {
            rooms.me = name
            let owner = GroupsModel(rooms: rooms)
            let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
            let group = try #require(owner.group(room))
            let text = try #require(group.channels.first { $0.kind == .text })
            if role == .guest {
                // A Matrix guest is invited to just one channel.
                try await rooms.invite("ana", level: role.rawValue, to: room)
                try await rooms.invite("ana", level: role.rawValue, to: text.room)
            } else {
                #expect(await owner.invite("ana", as: role, to: group))
            }
            bindings[text.room] = rooms.rooms[text.room]?.timeline
            rooms.rooms[text.room]?.timeline = [.roles([name: GroupRole.owner.rawValue]), .unreadable(id: "binding", sender: name, date: .now)]
        }
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let invites = model.invites
        #expect(invites.count == 2)
        for invite in invites { await model.accept(invite) }
        await model.load()
        #expect(model.pendingChannels == Set(invites))
        for invite in invites {
            #expect(model.inviteRoles[invite] == (invite.inviter == "sam" ? .admin : .guest))
        }
        for (room, history) in bindings {
            #expect(rooms.membership(in: room) == .joined)
            rooms.rooms[room]?.timeline = history
        }
        await model.load()
        #expect(model.invites.isEmpty)
        #expect(model.inviteRoles.isEmpty)
    }

    @Test func supersededCreationRefreshLeavesOpenForNextVerifiedLoad() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        var opened: [String] = []
        model.openChannel = { _, title in opened.append(title) }
        rooms.beforeGroups = {
            rooms.beforeGroups = nil
            rooms.unavailableReason = "Offline"
            await model.load()
            rooms.unavailableReason = nil
        }
        #expect(await model.addChannel("Proofs", to: group))
        #expect(opened.isEmpty)
        await model.load()
        await model.load()
        #expect(opened == ["#proofs"])
    }
}
