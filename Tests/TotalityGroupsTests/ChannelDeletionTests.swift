import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
struct ChannelDeletionTests {
    @Test func onlyPowerAtRemovalCountsAndRenameCannotResurrect() throws {
        let id = "!proofs:totality"
        let removal = try GroupPost.channelRemoved(id).encoded()
        let history = SharedRoomHistory(events: [
            .roles(["sam": 100, "ana": 50]),
            .post(id: "1", sender: "sam", date: .now, body: try GroupPost.group(name: "Studio", template: .empty, showStatus: false).encoded()),
            .post(id: "2", sender: "sam", date: .now, body: try GroupPost.channel(id, name: "proofs", order: 0).encoded()),
            .post(id: "3", sender: "ana", date: .now, body: removal),
            .roles(["sam": 100, "ana": 75])
        ], members: [], isEncrypted: true)
        #expect(Group.reading(history, room: "!studio")?.channels.first?.name == "proofs")
        let after = SharedRoomHistory(events: history.events + [
            .post(id: "4", sender: "ana", date: .now, body: removal),
            .roles(["sam": 100, "ana": 50]),
            .post(id: "5", sender: "sam", date: .now, body: try GroupPost.channel(id, name: "late", order: 0).encoded())
        ], members: [], isEncrypted: true)
        let group = try #require(Group.reading(after, room: "!studio"))
        #expect(group.channels.isEmpty)
        #expect(group.retired.map(\.room) == [id])
    }

    @Test func partialKickRetryAndNameReuse() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(group.channels.first { $0.kind == .text })
        #expect(await model.invite("ana", as: .member, to: group))
        rooms.rooms[channel.room]?.joined.insert("sam")
        rooms.ignoreKick.insert("sam")
        rooms.loseReceipt.insert(.channelRemoved)
        #expect(await model.deleteChannel(channel, in: group) == false)
        #expect(model.unfinishedDeletions[channel.room] == ["sam"])
        #expect(rooms.rooms[channel.room]?.invited.isEmpty == true)
        #expect(rooms.membership(in: channel.room) == .joined)
        #expect(model.group(id)?.channels.contains(channel) == false)
        #expect(await model.renameChannel(channel, to: "late", in: group) == false)
        #expect(await model.addChannel(channel.name, to: group))
        rooms.ignoreKick.removeAll()
        rooms.failForget.insert(channel.room)
        #expect(await model.deleteChannel(channel, in: group) == false)
        #expect(rooms.rooms[channel.room]?.joined.isEmpty == true)
        rooms.failForget.removeAll()
        #expect(await model.deleteChannel(channel, in: group))
        #expect(rooms.forgotten.contains(channel.room))
        #expect(model.unfinishedDeletions.isEmpty)
        let latest = try #require(model.group(id))
        #expect(latest.channels.contains { $0.name == channel.name && $0.room != channel.room })
        let ana = try #require(latest.members.first { $0.username == "ana" })
        #expect(await model.remove(ana, from: latest))
    }

    @Test func adminRetiresAndOwnerFinishes() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let id = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(id))
        #expect(await owner.invite("ana", as: .admin, to: group))
        rooms.me = "ana"
        try await rooms.accept(id)
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        let channel = try #require(group.channels.first { $0.kind == .text })
        #expect(await admin.deleteChannel(channel, in: group) == false)
        #expect(admin.unfinishedDeletions[channel.room] == ["mckay"])
        rooms.me = "mckay"
        await owner.load()
        let updated = try #require(owner.group(id))
        #expect(owner.pendingDeletions(in: updated) == [channel])
        #expect(await owner.deleteChannel(channel, in: updated))
        #expect(rooms.rooms[channel.room]?.joined.isEmpty == true)
    }

    @Test func failedPublicationAndMemberAttemptLeaveAccessIntact() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let id = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(id))
        let channel = try #require(group.channels.first { $0.kind == .text })
        #expect(await owner.invite("ana", as: .member, to: group))
        rooms.failPostTo.insert(id)
        #expect(await owner.deleteChannel(channel, in: group) == false)
        #expect(rooms.rooms[channel.room]?.invited == ["ana"])
        rooms.failPostTo.removeAll()
        rooms.me = "ana"
        try await rooms.accept(id)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        #expect(await member.deleteChannel(channel, in: group) == false)
        #expect(rooms.rooms[channel.room]?.joined == ["ana", "mckay"])
        rooms.me = "mckay"
        rooms.failLeave.insert(channel.room)
        #expect(await owner.deleteChannel(channel, in: group) == false)
        #expect(rooms.rooms[channel.room]?.joined == ["mckay"])
        #expect(rooms.forgotten.isEmpty)
        rooms.failLeave.removeAll()
        #expect(await owner.deleteChannel(channel, in: group))
        rooms.me = "ana"
        await member.load()
        #expect(member.group(id)?.channels.contains(channel) == false)
    }
}
