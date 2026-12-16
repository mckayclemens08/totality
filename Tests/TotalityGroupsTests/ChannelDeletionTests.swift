import Foundation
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
        // Deleting is the owner's alone, so an admin's removal never counts, at any power.
        let group = try #require(Group.reading(after, room: "!studio"))
        #expect(group.channels.map(\.name) == ["late"])
        #expect(group.retired.isEmpty)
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

    @Test func adminCannotRetireOrLock() async throws {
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
        #expect(admin.unfinishedDeletions.isEmpty)
        #expect(rooms.locked.isEmpty)
        #expect(admin.group(id)?.channels.contains(channel) == true)
        rooms.me = "mckay"
        await owner.load()
        let updated = try #require(owner.group(id))
        #expect(owner.pendingDeletions(in: updated).isEmpty)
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
    @Test(arguments: [true, false])
    func currentPromotionNeverAuthorizesEarlierPosts(reachedStart: Bool) throws {
        let id = "!proofs:totality"
        func event(_ sender: String, _ post: GroupPost) throws -> SharedRoomEvent {
            .post(id: UUID().uuidString, sender: sender, date: .now, body: try post.encoded())
        }
        let timeline = try [
            event("sam", .group(name: "Studio", template: .empty, showStatus: false)),
            event("sam", .channel(id, name: "proofs", order: 0)),
            event("ana", .group(name: "Forged", template: .empty, showStatus: false)),
            event("ana", .channel(id, name: "changed", order: 1)),
            event("ana", .channel("!fake:totality", name: "fake", order: 2)),
            event("ana", .channelRemoved(id)),
            event("ana", GroupPost(kind: .snapshot, name: "Studio", template: .empty, entries: [
                .init(room: id, name: "proofs", order: 0, retired: true)
            ]))
        ]
        let members = [SharedRoomMember(username: "ana", level: 75)]
        func read(_ events: [SharedRoomEvent]) throws -> Group {
            let history = SharedRoomHistory.reading(timeline: events, creators: ["sam"], members: members, reachedStart: reachedStart)
            return try #require(Group.reading(history, room: "!studio"))
        }
        let group = try read(timeline)
        #expect(group.name == "Studio")
        #expect(group.channels.map(\.name) == ["proofs"])
        #expect(group.retired.isEmpty)
        #expect(group.role(of: "ana") == .admin)
        let removed = try read(timeline + [event("sam", .channelRemoved(id)), timeline[1]])
        #expect(removed.channels.isEmpty)
        #expect(removed.retired.map(\.room) == [id])
    }

    @Test func retiredSnapshotOverridesEarlierAndLaterListings() throws {
        let id = "!proofs:totality"
        func snapshot(_ retired: Bool) throws -> SharedRoomEvent {
            let post = GroupPost(kind: .snapshot, name: "Studio", template: .empty, entries: [
                .init(room: id, name: "proofs", order: 0, retired: retired)
            ])
            return .post(id: UUID().uuidString, sender: "sam", date: .now, body: try post.encoded())
        }
        let history = try SharedRoomHistory(events: [.roles(["sam": 100]), snapshot(false), snapshot(true),
            .unreadable(id: "gap", sender: "sam", date: .now), snapshot(false)], members: [], isEncrypted: true)
        let group = try #require(Group.reading(history, room: "!studio"))
        #expect(group.channels.isEmpty)
        #expect(group.retired.map(\.room) == [id])
        #expect(group.hasUnreadable)
    }

    @Test func aFailedLeaveStaysRetryable() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(group.channels.first { $0.kind == .text })
        rooms.failLeave = [channel.room]
        #expect(await model.deleteChannel(channel, in: group) == false)
        let retired = try #require(model.group(id))
        #expect(model.pendingDeletions(in: retired).contains(channel))
        rooms.failLeave = []
        #expect(await model.deleteChannel(channel, in: retired))
        #expect(rooms.forgotten.contains(channel.room))
    }

    @Test func lockPreservesOtherPowerSettings() throws {
        let input = Data(#"{"invite":75,"events_default":0,"users":{"ana":75},"events":{"custom":50},"kick":75}"#.utf8)
        let data = try ChannelLock.powerLevels(input)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["invite"] as? Int == 100)
        #expect(object["events_default"] as? Int == 100)
        #expect(object["kick"] as? Int == 75)
        #expect(object["users"] as? [String: Int] == ["ana": 75])
        #expect(object["events"] as? [String: Int] == ["custom": 50, "m.room.join_rules": 100, "m.room.power_levels": 100])
    }

    @Test func lockFailureStopsKicksAndLateAdminInviteIsDenied() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(group.channels.first { $0.kind == .text })
        #expect(await model.invite("ana", as: .admin, to: group))
        rooms.failLock = true
        #expect(await model.deleteChannel(channel, in: group) == false)
        #expect(rooms.rooms[channel.room]?.invited == ["ana"])
        #expect(rooms.rosterReads == 0)
        #expect(model.group(id)?.emptiedRooms.isEmpty == true)
        rooms.failLock = false
        var denied = false
        rooms.afterRoster = { [unowned rooms] in
            rooms.me = "ana"
            defer { rooms.me = "mckay" }
            do { try await rooms.invite("sam", level: 50, to: channel.room) }
            catch { denied = true }
        }
        #expect(await model.deleteChannel(channel, in: group))
        #expect(denied)
        #expect(rooms.rooms[channel.room]?.invited.isEmpty == true)
    }

    @Test func forgetSurvivesRelaunchAndStaleCacheCannotRestore() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
        defer { GroupsModel.discardNames(for: account) }
        let id = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(id))
        let channel = try #require(group.channels.first { $0.kind == .text })
        let old = try #require(rooms.rooms[id]?.timeline)
        rooms.failForget.insert(channel.room)
        #expect(await model.deleteChannel(channel, in: group) == false)
        let retry = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
        await retry.load()
        let retired = try #require(retry.group(id))
        #expect(retry.pendingDeletions(in: retired) == [channel])
        let other = UUID()
        defer { GroupsModel.discardNames(for: other) }
        let unrelated = GroupsModel(rooms: rooms, defaults: defaults, accountID: other)
        await unrelated.load()
        #expect(unrelated.pendingDeletions(in: retired).isEmpty)
        rooms.failForget.removeAll()
        #expect(await retry.deleteChannel(channel, in: retired))
        #expect(rooms.rosterReads == 2)
        rooms.rooms[id]?.timeline = old
        let relaunched = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
        await relaunched.load()
        #expect(relaunched.group(id)?.channels.contains(channel) == false)
        #expect(relaunched.pendingDeletions(in: retired).isEmpty)
    }

    @Test func purgeDropsRoomCopiesAndKeepsUnrelatedData() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let id = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let room = try #require(model.group(id)?.channels.first?.room)
        rooms.counts[room] = 5
        await model.load()
        #expect(model.unread[room] == 5)
        let empty = SharedRoomHistory(events: [], members: [], isEncrypted: true)
        model.wikis[room] = Wiki.reading(empty)
        model.calendars[room] = GroupCalendar.reading(empty)
        let revision = model.forumRevision
        model.clearChannelCopies(room)
        #expect(model.wikis[room] == nil)
        #expect(model.calendars[room] == nil)
        #expect(model.forumRevision > revision)
        #expect(model.unread[room] == nil)
        #expect(model.lastIncrease[room] == nil)
        #expect(model.cachedNames[id] == "Studio")
    }

    @Test func deletionCopy() {
        #expect(ChannelEditor.deleteTitle(owner: false, retired: false) == "Only the owner can delete this channel.")
        #expect(ChannelEditor.confirmation("proofs") == "Delete #proofs? Everyone loses access to this channel. This can't be undone.")
    }
}
