import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite struct ChannelsAndForumTests {
    @Test func emptyTabsAreHiddenButTheOpenOneStays() {
        #expect(GroupView.shownTabs(docs: false, calendar: true, forum: false, agents: false, open: "Chat") == ["Chat", "Calendar"])
        #expect(GroupView.shownTabs(docs: false, calendar: false, forum: false, agents: false, open: "Forum") == ["Chat", "Forum"])
        #expect(GroupView.shownTabs(docs: true, calendar: true, forum: true, agents: true, open: "Chat")
                == ["Chat", "Docs", "Calendar", "Forum", "Agents"])
    }

    @Test("A group only you have joined offers to invite people; once someone joins it stops")
    func justYouSoFar() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(owner.isJustYou(try #require(owner.group(room))))
        #expect(try await owner.invite("ana", as: .member, to: #require(owner.group(room))))
        #expect(owner.isJustYou(try #require(owner.group(room))), "asked but not here yet")
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        #expect(!ana.isJustYou(try #require(ana.group(room))))
        rooms.me = "mckay"
        await owner.load()
        #expect(!owner.isJustYou(try #require(owner.group(room))))
    }

    @Test func topicRowSaysLockedOrWhoAnswered() {
        let tent = UUID()
        var topic = Forum.Item(id: tent, author: "priya", date: .now, title: "Tent", tags: ["Gear"], body: "")
        #expect(ForumView.detail(topic, answeredBy: "sam") == "Gear · Answered by sam")
        topic.lockedBy = "dana"
        #expect(ForumView.detail(topic, answeredBy: "sam") == "Gear · Locked")
    }

    @Test func removalNoticeNamesWhoDidIt() {
        #expect(GroupRemovedView.words(remover: "dana") == "@dana removed you. Anything in your Reader is still yours.")
        #expect(GroupsModel.Removal(id: "1", room: "r", name: "n", by: "@dana:example.org").remover == "dana")
    }
}

@MainActor
@Suite(ScratchFolder()) struct ChannelsAndForumTwoUserTests {
    @Test("Someone without access can't read or post in a channel, and once removed keeps only the notice")
    func lockedOutThenRemoved() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .club, showStatus: false))
        #expect(await owner.invite("mia", as: .guest, to: try #require(owner.group(room))))
        rooms.me = "mia"
        try await rooms.accept(room)
        let guest = GroupsModel(rooms: rooms)
        await guest.load()
        let group = try #require(guest.group(room))
        let hidden = try #require(group.channels.first { $0.kind == .text })
        // No rows, and so no preview or count, for a channel this person isn't in.
        #expect(guest.channels(of: group).isEmpty)
        #expect(rooms.membership(in: hidden.room) != .joined)
        await #expect(throws: (any Error).self) { try await guest.forum(in: group) }
        await #expect(throws: (any Error).self) {
            try await guest.send(ForumPost(kind: .topic, id: UUID(), title: "Hello", tags: [], body: ""), in: group)
        }

        rooms.me = "mckay"
        await owner.load()
        let current = try #require(owner.group(room))
        let mia = try #require(current.members.first { $0.username == "mia" })
        #expect(await owner.remove(mia, from: current))
        rooms.me = "mia"
        await guest.load()
        #expect(guest.group(room) == nil)
        #expect(guest.savedGroup(room) == nil)
        #expect(guest.wasRemoved(from: room))
        let removal = try #require(guest.removals.first { $0.room == room })
        #expect(removal.remover == "mckay")
        guest.dismiss(removal)
        #expect(!guest.wasRemoved(from: room))
    }

    @Test("A channel closed to someone shows them nothing of it, and losing it takes the copies on their phone")
    func restrictedChannel() async throws {
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .club, showStatus: false))
        #expect(await owner.invite("mia", as: .guest, to: try #require(owner.group(room))))
        rooms.me = "mia"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.addChannel("proofs", to: try #require(owner.group(room)), guests: ["mia"]))
        #expect(await owner.addChannel("money", to: try #require(owner.group(room)), guests: []))
        let listed = try #require(owner.group(room)).channels
        let proofs = try #require(listed.first { $0.name == "proofs" })
        let money = try #require(listed.first { $0.name == "money" })
        #expect(rooms.rooms[money.room]?.joined.contains("mia") == false)
        #expect(rooms.rooms[money.room]?.invited.contains("mia") == false)

        rooms.me = "mia"
        let account = UUID()
        let guest = GroupsModel(rooms: rooms, accountID: account, cacheRoot: root.appending(path: "cache"))
        guest.snapshotStore = .encrypted(rootKey: try ContentRootKey.generate(), account: account.uuidString,
                                         baseDirectory: root.appending(path: "saved"))
        let search = GroupSearchStore(directory: root.appending(path: "search"), storeKey: Data(repeating: 3, count: 32))
        guest.searchStorage = { search }
        await guest.restoreSaved()
        await guest.load()
        await guest.load()
        var group = try #require(guest.group(room))
        #expect(guest.channels(of: group).map(\.room) == [proofs.room])

        // Never let in: nothing to read, preview, count, search or ask about, and no people.
        #expect(!guest.homeRows.contains { $0.activity.contains("money") })
        #expect(guest.shownUnread(money, in: group) == 0)
        #expect(!guest.shownChannels(of: group).contains { $0.room == money.room })
        await #expect(throws: (any Error).self) { try await rooms.freshMembers(of: money.room) }
        let owners = try #require(group.members.first { $0.username == "mckay" })
        #expect((try? await guest.guestChannels(of: owners, in: group))?.contains(money.room) != true)
        await guest.savingSaved?.value
        let saved = try #require(guest.snapshotStore)
        let before = try #require(await saved.load(GroupsSnapshot.self, key: GroupsSnapshot.key)?.groups.first)
        #expect(before.channels.map(\.channel.room) == [proofs.room])

        // Let in once, searched, then taken out.
        var index = try await search.restore(room, rooms: [proofs.room])
        index.replace(proofs.room, with: [SearchRow(.messages, channel: proofs, event: "$1", author: "mckay",
                                                    date: .now, text: "final print order")])
        try await search.save(index, in: room)
        rooms.me = "mckay"
        await owner.load()
        let mia = try #require(owner.group(room)?.members.first { $0.username == "mia" })
        #expect(await owner.setGuestChannels([], for: mia, in: try #require(owner.group(room)), only: proofs.room)?.isDone == true)
        rooms.me = "mia"
        await guest.load()
        await guest.savingSaved?.value
        group = try #require(guest.group(room))
        #expect(guest.channels(of: group).isEmpty)
        #expect(guest.unreadCount(group) == 0)
        await #expect(throws: (any Error).self) { try await rooms.freshMembers(of: proofs.room) }
        let after = try #require(await saved.load(GroupsSnapshot.self, key: GroupsSnapshot.key)?.groups.first)
        #expect(after.channels.isEmpty)
        #expect(after.unread.isEmpty)
        #expect(try await search.load(room).rows.isEmpty)
        // A search that began before can't put the rows back.
        try await search.save(index, in: room)
        #expect(try await search.load(room).rows.isEmpty)
    }

    @Test("Declines and opened dates live in the sealed copy, move out of plain settings and go at sign-out")
    func docNotesAreSealed() async throws {
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "notes.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        let model = GroupsModel(rooms: FakeRooms(), defaults: defaults, accountID: account,
                                cacheRoot: root.appending(path: "cache"))
        let key = "groups.docOpened.\(model.agentStore.account)"
        defaults.set(["!doc": Date(timeIntervalSince1970: 100)], forKey: key)
        let store = SavedSnapshotStore.encrypted(rootKey: try ContentRootKey.generate(), account: account.uuidString,
                                                 baseDirectory: root.appending(path: "saved"))
        model.snapshotStore = store
        await model.restoreSaved()
        await model.savingSaved?.value
        #expect(defaults.object(forKey: key) == nil)
        #expect(await store.load(GroupsSnapshot.self, key: GroupsSnapshot.key)?.opened?["!doc"] != nil)
        model.eraseSaved()
        #expect(model.docOpenedKept.isEmpty)
    }

    @Test func deletingNeedsTheExactName() {
        #expect(GroupDeleteConfirm.matches("Trail Crew", "Trail Crew"))
        #expect(!GroupDeleteConfirm.matches("trail crew", "Trail Crew"))
        #expect(!GroupDeleteConfirm.matches("Trail Crew ", "Trail Crew"))
        #expect(GroupDeleteConfirm.consequence(docs: 612, hasArticles: false)
                == "Everyone loses the chats and 612 docs. This can’t be undone. Saved copies may remain.")
    }

    @Test func removalNoticeUsesTheNameWhenKnown() {
        #expect(GroupRemovedView.words(remover: "dana", name: "Dana Whitfield")
                == "Dana Whitfield removed you. Anything in your Reader is still yours.")
    }
}
