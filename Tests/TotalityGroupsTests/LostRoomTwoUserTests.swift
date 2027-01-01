import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Removed from one channel or doc while staying in the group.
@MainActor
struct LostRoomTwoUserTests {
    private func setUp() async throws -> (rooms: FakeRooms, ana: GroupsModel, group: Group, channel: GroupChannel) {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let id = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(id))
        #expect(await owner.invite("ana", as: .member, to: group))
        let channel = try #require(group.channels.first { $0.kind == .text })
        rooms.me = "ana"
        try await rooms.accept(id)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        #expect(rooms.membership(in: channel.room) == .joined)
        return (rooms, ana, group, channel)
    }

    private func kick(_ rooms: FakeRooms, from room: String) async throws {
        rooms.me = "mckay"
        try await rooms.remove("ana", from: room)
        rooms.me = "ana"
    }

    @Test func removedFromOneChannelForgetsItAndLetBackInGetsItAgain() async throws {
        let (rooms, ana, group, channel) = try await setUp()
        ana.unread[channel.room] = 3
        try await kick(rooms, from: channel.room)
        await ana.load()
        #expect(rooms.forgotten.contains(channel.room))
        #expect(!rooms.forgotten.contains(group.room))
        #expect(ana.unread[channel.room] == nil)
        #expect(ana.group(group.room) != nil)
        #expect(!ana.channels(of: group).contains { $0.room == channel.room })

        rooms.me = "mckay"
        try await rooms.invite("ana", level: 0, to: channel.room)
        rooms.me = "ana"
        await ana.load()
        #expect(rooms.membership(in: channel.room) == .joined)
    }

    @Test func offlineUnknownOrOwnLeaveForgetsNothing() async throws {
        let (rooms, ana, group, channel) = try await setUp()
        try await kick(rooms, from: channel.room)
        rooms.offline = true
        await ana.forgetLostRooms([group])
        rooms.offline = false
        rooms.unknownMembership = [channel.room]
        await ana.forgetLostRooms([group])
        rooms.unknownMembership = []
        rooms.changes["ana"]?[channel.room] = nil
        await ana.forgetLostRooms([group])
        rooms.changes["ana", default: [:]][channel.room] = .ownLeave
        await ana.forgetLostRooms([group])
        #expect(rooms.forgotten.isEmpty)
    }

    @Test func aForgetThatFailsIsTriedAgainAndAWholeGroupKeepsItsRooms() async throws {
        let (rooms, ana, group, channel) = try await setUp()
        try await kick(rooms, from: channel.room)
        rooms.failForget = [channel.room]
        await ana.load()
        #expect(rooms.forgotten.isEmpty)
        rooms.failForget = []
        await ana.load()
        #expect(rooms.forgotten == [channel.room])

        let (other, second, whole, chat) = try await setUp()
        try await kick(other, from: chat.room)
        try await kick(other, from: whole.room)
        await second.load()
        #expect(other.forgotten.isEmpty)
        #expect(second.removals.map(\.room) == [whole.room])
    }

    @Test func aDocAccessTakenAwayForgetsItsRoom() async throws {
        let (rooms, ana, group, channel) = try await setUp()
        try await kick(rooms, from: channel.room)
        var listed = Group(room: group.room, name: group.name, template: .empty, showStatus: false, channels: [], members: [])
        listed.docs = [GroupDoc(room: channel.room, docKind: .reader, order: 0)]
        await ana.forgetLostRooms([listed])
        #expect(rooms.forgotten == [channel.room])
    }
}
