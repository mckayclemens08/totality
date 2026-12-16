import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite struct ChannelEditorTests {
    @Test func validateAndRetryWithoutChangingRooms() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(group.channels.first { $0.name == "general" })
        let count = rooms.rooms.count
        let before = rooms.rooms[channel.room]?.timeline.count
        for invalid in ["  ", "#RANDOM", String(repeating: "a", count: GroupNames.channelLimit + 1)] {
            #expect(await model.renameChannel(channel, to: invalid, in: group) == false)
            #expect(model.notice != nil)
            #expect(await model.addChannel(invalid, to: group) == false)
        }
        rooms.failPostTo.insert(id)
        #expect(await model.renameChannel(channel, to: "Print proofs", in: group) == false)
        #expect(!model.isWorking)
        #expect(model.group(id)?.channels.contains(channel) == true)
        rooms.failPostTo.remove(id)
        #expect(await model.renameChannel(channel, to: "Print proofs", in: group))
        let updated = try #require(model.group(id)?.channels.first { $0.room == channel.room })
        #expect(updated.name == "print-proofs")
        #expect(updated.order == channel.order)
        #expect(rooms.rooms[channel.room]?.timeline.count == before)
        #expect(await model.addChannel("#PRINT PROOFS", to: group) == false)
        #expect(await model.renameChannel(channel, to: "stale", in: group) == false)
        #expect(rooms.rooms.count == count)
    }

    @Test(arguments: [GroupRole.admin, .member])
    func permissions(role: GroupRole) async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let id = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(try await owner.invite("priya", as: role, to: #require(owner.group(id))))
        rooms.me = "priya"
        try await rooms.accept(id)
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let group = try #require(model.group(id))
        let channel = try #require(model.channels(of: group).first { $0.kind == .text })
        #expect(await model.addChannel("proofs", to: group) == false)
        let saved = await model.renameChannel(channel, to: "proofs", in: group)
        #expect(saved == role.manages)
        #expect(model.group(id)?.channels.first?.name == (role.manages ? "proofs" : "general"))
    }

    @MainActor private final class Mutes: RoomMuting {
        var muted = Set<String>()
        func isRoomMuted(_ room: String) -> Bool { muted.contains(room) }
        func setRoomMuted(_ room: String, muted on: Bool) async {
            if on { muted.insert(room) } else { muted.remove(room) }
        }
    }

    @Test func groupMuteSurvivesReloadAndPreservesIndividualChoices() async throws {
        let rooms = FakeRooms()
        let mutes = Mutes()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = GroupsModel(rooms: rooms, defaults: defaults, muting: mutes)
        let id = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(model.channels(of: group).first { $0.kind == .text })
        await model.muteChannel(channel, in: group, muted: true)
        #expect(mutes.muted == [channel.room])
        await model.muteGroup(group, muted: true)
        #expect(mutes.muted == Set([id] + model.channels(of: group).map(\.room)))
        let restored = GroupsModel(rooms: rooms, defaults: defaults, muting: mutes)
        await restored.load()
        #expect(restored.groupMuted(group))
        #expect(await restored.addChannel("proofs", to: group))
        let proofs = try #require(restored.group(id)?.channels.first { $0.name == "proofs" })
        #expect(restored.channelMuted(proofs))
        await restored.muteGroup(group, muted: false)
        #expect(mutes.muted == [channel.room])
        await restored.muteChannel(channel, in: group, muted: false)
        #expect(mutes.muted.isEmpty)
    }
}
