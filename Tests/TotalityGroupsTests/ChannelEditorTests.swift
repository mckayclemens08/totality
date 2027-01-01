import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite struct ChannelEditorTests {
    @Test func channelEditsAffectOnlySelectedJoinedGuestsAndOnlyThatChannel() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio North", template: .club, showStatus: false))
        for handle in ["sam", "ana"] {
            #expect(try await model.invite(handle, as: .guest, to: #require(model.group(id))))
        }
        rooms.rooms[id]?.invited.remove("sam")
        rooms.rooms[id]?.joined.insert("sam")
        await model.load()
        let group = try #require(model.group(id))
        #expect(await model.addChannel("proofs", to: group, guests: ["sam", "ana"]))
        let live = try #require(model.group(id))
        let proofs = try #require(live.channels.first { $0.name == "proofs" })
        let other = try #require(live.channels.first { $0.kind == .text && $0.room != proofs.room })
        let sam = try #require(live.members.first { $0.username == "sam" })
        #expect(rooms.rooms[proofs.room]?.levels["sam"] == GroupRole.guest.rawValue)
        #expect(rooms.rooms[proofs.room]?.invited.contains("ana") == false)
        #expect(await model.setGuestChannels([other.room], for: sam, in: live, only: other.room)?.isDone == true)
        #expect(try await model.guestChannels(of: sam, in: live) == [proofs.room, other.room])
        #expect(await model.setGuestChannels([], for: sam, in: live, only: proofs.room)?.isDone == true)
        #expect(try await model.guestChannels(of: sam, in: live) == [other.room])
    }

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
        var muteAccount: String?
        var muted = Set<String>()
        var origins: [String: String] = [:]
        var onMute: (() async -> Void)?
        func setGroupMute(_ room: String, group: String, muted on: Bool) async {
            guard on || origins[room] == group else { return }
            await setRoomMuted(room, muted: on)
            origins[room] = on ? group : nil
            await onMute?()
        }
        func isRoomMuted(_ room: String) -> Bool { muted.contains(room) }
        func setRoomMuted(_ room: String, muted on: Bool) async {
            origins[room] = nil
            if on { muted.insert(room) } else { muted.remove(room) }
        }
    }

    @Test func notificationsSheetChoicesMuteAndUnmute() async throws {
        let rooms = FakeRooms()
        let mutes = Mutes()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = GroupsModel(rooms: rooms, defaults: defaults, muting: mutes)
        let id = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(model.channels(of: group).first { $0.kind == .text })
        await model.setMuteLevel(.nothing, for: group)
        #expect(model.muteLevel(of: group) == .nothing)
        #expect(mutes.muted.contains(channel.room))
        await model.setMuteLevel(.everything, for: group)
        #expect(model.muteLevel(of: group) == .everything)
        #expect(!mutes.muted.contains(channel.room))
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

extension ChannelEditorTests {
    @Test func replayRejectsForgedPostsAndPreservesPreDemotionEdit() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let channel = try #require(model.group(id)?.channels.first { $0.kind == .text })
        func post(_ name: String) throws {
            let body = try GroupPost.channel(channel.room, name: name, order: channel.order).encoded()
            rooms.post(body, to: id, as: "priya")
        }
        try await rooms.setLevel(GroupRole.member.rawValue, for: "priya", in: id)
        try post("forged")
        await model.load()
        #expect(model.group(id)?.channels.contains(channel) == true)
        try await rooms.setLevel(GroupRole.admin.rawValue, for: "priya", in: id)
        try post("proofs")
        try await rooms.setLevel(GroupRole.member.rawValue, for: "priya", in: id)
        try post("after-demotion")
        let replay = Group.reading(try await rooms.history(of: id), room: id)
        #expect(replay?.channels.first { $0.room == channel.room }?.name == "proofs")
    }

    @Test func firstServerRenameWinsAndLaterEditorReportsFailure() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        try await rooms.setLevel(GroupRole.admin.rawValue, for: "priya", in: id)
        let group = try #require(model.group(id))
        let first = try #require(group.channels.first { $0.name == "general" })
        let second = try #require(group.channels.first { $0.name == "random" })
        let winner = try GroupPost.channel(first.room, name: "print-proofs", order: first.order).encoded()
        rooms.beforePost = {
            rooms.beforePost = nil
            rooms.post(winner, to: id, as: "priya")
        }
        #expect(await model.renameChannel(second, to: "#Print Proofs", in: group) == false)
        #expect(model.notice != nil)
        let updated = try #require(model.group(id))
        #expect(updated.channels.filter { $0.name == "print-proofs" }.map(\.room) == [first.room])
        #expect(updated.channels.contains(second))
    }

    @Test func aRenameBeatenBySomeoneElsesSaysSo() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        model.renameRecheck = .milliseconds(1)
        let id = try #require(await model.create(name: "The Party", template: .empty, showStatus: false))
        try await rooms.setLevel(GroupRole.admin.rawValue, for: "priya", in: id)
        await model.load()
        let group = try #require(model.group(id))
        let channel = try #require(model.channels(of: group).first { $0.kind == .text })
        var theirs = GroupPost.channel(channel.room, name: "their-name", order: channel.order)
        theirs.renameID = UUID()
        let body = try theirs.encoded()
        rooms.afterPost = {
            rooms.afterPost = nil
            rooms.post(body, to: id, as: "priya")
        }
        #expect(await model.renameChannel(channel, to: "mine", in: group) == false)
        #expect(model.notice == "Someone else just renamed this channel to #their-name.")
    }

    /// The rename's own post makes the phone look again, and that newer look takes over from the rename's.
    @Test func aRenameOvertakenByAnotherRefreshStillSucceeds() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        model.renameRecheck = .milliseconds(1)
        let id = try #require(await model.create(name: "The Party", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(model.channels(of: group).first { $0.kind == .text })
        rooms.beforePost = {
            rooms.beforePost = nil
            Task { @MainActor in for _ in 0..<3 { await model.load() } }
        }
        #expect(await model.renameChannel(channel, to: "Inauguration", in: group))
        #expect(model.notice == nil)
        await model.load()
        #expect(model.group(id)?.channels.contains { $0.room == channel.room && $0.name == "inauguration" } == true)
    }

    @Test func refreshDuringGroupMuteReconcilesNewChannelAndHonorsManualChanges() async throws {
        let rooms = FakeRooms()
        let mutes = Mutes()
        let model = GroupsModel(rooms: rooms, muting: mutes)
        let id = try #require(await model.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        mutes.onMute = {
            mutes.onMute = nil
            #expect(await model.addChannel("proofs", to: group))
        }
        await model.muteGroup(group, muted: true)
        let proofs = try #require(model.group(id)?.channels.first { $0.name == "proofs" })
        #expect(mutes.isRoomMuted(proofs.room))
        await mutes.setRoomMuted(proofs.room, muted: false)
        await model.load()
        #expect(!mutes.isRoomMuted(proofs.room))
        await mutes.setRoomMuted(proofs.room, muted: true)
        await model.muteGroup(group, muted: false)
        #expect(mutes.muted == [proofs.room])
    }

    @Test func switchingPreservesPreferencesAndSignOutClearsOnlyThatAccount() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rooms = FakeRooms()
        let a = UUID(), b = UUID()
        func open(_ account: UUID) -> GroupsModel {
            let mutes = Mutes()
            mutes.muteAccount = account.uuidString.lowercased()
            return GroupsModel(rooms: rooms, defaults: defaults, accountID: account, muting: mutes)
        }
        let first = open(a)
        let id = try #require(await first.create(name: "Studio North", template: .empty, showStatus: false))
        let group = try #require(first.group(id))
        await first.muteGroup(group, muted: true)
        await first.closeCalendar()
        let second = open(b)
        await second.load()
        #expect(!second.groupMuted(group))
        await second.muteGroup(group, muted: true)
        #expect(open(a).groupMuted(group))
        second.signedOut(account: b)
        #expect(!second.groupMuted(group))
        #expect(!open(b).groupMuted(group))
        #expect(open(a).groupMuted(group))
    }
}
