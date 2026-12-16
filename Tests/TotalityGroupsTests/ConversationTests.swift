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
}
