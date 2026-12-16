import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

struct WikiTests {
    let id = UUID()
    let other = UUID()
    let roles = SharedRoomEvent.roles(["sam": 50, "priya": 50, "ana": 75, "lee": 10])
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func page(_ id: UUID, parent: UUID? = nil, title: String = "Studio hours") -> WikiPost {
        WikiPost(kind: .page, id: id, parent: parent, title: title, body: "**Friday** with @sam", order: 1)
    }

    private func event(_ post: WikiPost, _ sender: String = "sam", later: Bool = false) throws -> SharedRoomEvent {
        .post(id: UUID().uuidString, sender: sender, date: later ? now.addingTimeInterval(60) : now,
              body: try post.encoded())
    }

    private func read(_ events: [SharedRoomEvent], encrypted: Bool = true, restricted: Bool = false) -> Wiki {
        Wiki.reading(SharedRoomHistory(events: [roles] + events, members: [], isEncrypted: encrypted),
                     adminsOnly: restricted)
    }

    @Test func controlsWaitForOriginalMaker() throws {
        let original = try read([event(page(id)), event(page(other))])
        let snapshot = try original.snapshots().map {
            SharedRoomEvent.post(id: "snapshot", sender: "ana", date: now, body: $0)
        }
        let edit = try event(page(id, title: "Holiday hours"), "priya", later: true)
        let move = WikiPost(kind: .movePage, id: id, parent: other, order: 4)
        let remove = WikiPost(kind: .removePage, id: id)
        let result = try read([edit, event(remove, "priya"), event(move)] + snapshot)
        #expect(result.pages[id]?.author == "sam")
        #expect(result.pages[id]?.title == "Holiday hours")
        #expect(result.pages[id]?.parent == other)
        #expect(try read([edit, event(move, "priya")] + snapshot).pages[id]?.order == 1)
        #expect(try read([edit, event(remove)] + snapshot).pages[id] == nil)
        #expect(try read([event(remove)] + snapshot).pages[id] == nil)
        #expect(try read([event(move), event(page(id)), event(page(other))]).pages[id]?.order == 4)
    }

    @Test func cycleMoveLeavesBothMakersPositionsIntact() throws {
        let move = WikiPost(kind: .movePage, id: id, parent: other, order: 8)
        let wiki = try read([event(page(id)), event(page(other, parent: id), "priya"), event(move)])
        #expect(wiki.pages[id]?.order == 1)
        #expect(wiki.pages[other]?.parent == id)
        #expect(wiki.tree.map(\.depth) == [0, 1])
    }

    @Test func onlyAdminAccessCopiesCanNameAMaker() throws {
        var copy = page(id)
        copy.maker = "priya"
        #expect(try read([event(copy, "ana")]).pages[id]?.author == "ana")
        copy.accessMove = true
        #expect(try read([event(copy)]).pages[id]?.author == "sam")
        #expect(try read([event(page(id)), event(copy, "ana")]).pages[id]?.author == "sam")
    }

    @MainActor @Test func staleEditNeverPostsAfterRemovalOrRestriction() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let shared = try #require(group.channels.first { $0.kind == .wiki })
        let second = GroupsModel(rooms: rooms)
        await second.load()
        for key in [id, other] {
            try await owner.send(page(key), in: group, channel: shared)
            if key == id {
                try await second.changeAccess(key, in: group, from: shared)
            } else {
                try await second.send(WikiPost(kind: .removePage, id: key), in: group, channel: shared)
            }
            let before = rooms.rooms[shared.room]?.timeline
            owner.notice = nil
            do {
                try await owner.send(page(key, title: "Private schedule"), in: group, channel: shared, editing: true)
                Issue.record("Stale save succeeded")
            } catch {
                #expect(owner.notice != nil)
            }
            #expect(rooms.rooms[shared.room]?.timeline == before)
        }
    }

    @MainActor @Test func retiredAdminWikiBlocksDemotionAndRemovalUntilRevoked() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let admins = try #require(group.channels.first { $0.kind == .adminWiki })
        #expect(await owner.invite("sam", as: .admin, to: group))
        #expect(await owner.invite("ana", as: .admin, to: group))
        rooms.me = "sam"
        try await rooms.accept(room)
        try await rooms.accept(admins.room)
        rooms.me = "mckay"
        try await rooms.post(GroupPost.channelRemoved(admins.room).encoded(), to: room)
        await owner.load()
        let current = try #require(owner.group(room))
        let sam = try #require(current.members.first { $0.username == "sam" })
        let ana = try #require(current.members.first { $0.username == "ana" })
        rooms.failKick = [admins.room]
        #expect(await owner.setRole(.member, for: sam, in: current) == false)
        #expect(owner.group(room)?.role(of: "sam") == .admin)
        #expect(await owner.remove(ana, from: current) == false)
        rooms.failKick = []
        #expect(await owner.setRole(.member, for: sam, in: current))
        #expect(await owner.remove(ana, from: current))
        #expect(rooms.rooms[admins.room]?.invited.isEmpty == true)
        #expect(rooms.rooms[admins.room]?.joined.contains("sam") == false)
    }

    @MainActor @Test func failedRollbackKeepsAdminRoleUntilRevocation() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let admins = try #require(group.channels.first { $0.kind == .adminWiki })
        #expect(await owner.invite("sam", as: .member, to: group))
        rooms.me = "sam"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        let sam = try #require(owner.group(room)?.members.first { $0.username == "sam" })
        rooms.rooms[admins.room]?.timeline.append(.unreadable(id: "gap", sender: "mckay", date: now))
        rooms.failKick = [admins.room]
        #expect(await owner.setRole(.admin, for: sam, in: group) == false)
        #expect(rooms.rooms[admins.room]?.invited.contains("sam") == true)
        #expect(owner.group(room)?.role(of: "sam") == .admin)
        #expect(owner.notice != nil)
        #expect(owner.unfinishedRoles[room]?["sam"] != nil)
        rooms.failKick = []
        #expect(await owner.setRole(.member, for: sam, in: group))
        #expect(rooms.rooms[admins.room]?.invited.isEmpty == true)
    }

    @Test func parsingAndCaps() throws {
        var post = page(id, title: String(repeating: "a", count: 120))
        post.body = String(repeating: "b", count: 20_000)
        let raw = try post.encoded()
        #expect(WikiPost.decode(raw) == post)
        #expect(WikiPost.decode(raw + String(repeating: " ", count: 64_001 - raw.utf8.count)) == nil)
        func rejected(_ change: (inout WikiPost) -> Void) throws {
            var bad = post
            change(&bad)
            let body = String(decoding: try JSONEncoder().encode(bad), as: UTF8.self)
            #expect(WikiPost.decode(body) == nil)
            #expect(throws: SharedRoomError.self) { try bad.encoded() }
        }
        try rejected { $0.v = 2 }
        try rejected { $0.title = " " }
        try rejected { $0.title = String(repeating: "a", count: 121) }
        try rejected { $0.body = String(repeating: "b", count: 20_001) }
        try rejected { $0.body = String(repeating: "🌕", count: 20_000) }
        try rejected { $0.order = nil }
        #expect(!WikiPost(kind: .movePage, id: id).valid)
        #expect(!WikiPost(kind: .contentSnapshot, id: id, part: 0, parts: 1, chunk: Data([1])).valid)
    }

    @Test func editsNeverTransferOwnershipOrMovePages() throws {
        let events = try [event(page(id)), event(page(other)), event(page(id, parent: other, title: "Hours"), "priya")]
        let move = WikiPost(kind: .movePage, id: id, parent: other, order: 3)
        let remove = WikiPost(kind: .removePage, id: id)
        let result = try read(events + [event(move, "priya"), event(remove, "priya"), event(page(id), "lee")])
        #expect(result.pages[id]?.author == "sam")
        #expect(result.pages[id]?.title == "Hours")
        #expect(result.pages[id]?.parent == nil)
        #expect(result.pages[id]?.order == 1)
        #expect(read(events, encrypted: false).pages.isEmpty)
        #expect(read(events, restricted: true).pages.isEmpty)
        for sender in ["sam", "ana"] {
            let moved = try read(events + [event(move, sender)])
            #expect(moved.pages[id]?.parent == other)
            #expect(moved.tree.map(\.depth) == [0, 1])
            let gone = try read(events + [event(remove, sender), event(page(id))])
            #expect(gone.pages[id] == nil)
        }
    }

    @Test func demotionTakesEffectAtTheRoleEvent() throws {
        let move = WikiPost(kind: .movePage, id: id, order: 7)
        let result = try read([event(page(id)), event(move, "ana"), .roles(["ana": 50]),
                               event(WikiPost(kind: .movePage, id: id, order: 8), "ana"),
                               event(WikiPost(kind: .removePage, id: id), "ana"),
                               event(page(id, title: "Revised"), "ana")])
        #expect(result.pages[id]?.order == 7)
        #expect(result.pages[id]?.title == "Revised")
    }

    @Test func cyclesAndMissingParentsBecomeRoots() throws {
        let third = UUID()
        let wiki = try read([event(page(id, parent: other)), event(page(other, parent: id)),
                             event(page(third, parent: UUID()))])
        #expect(wiki.tree.count == 3)
        #expect(wiki.tree.allSatisfy { $0.depth == 0 && $0.page.parent == nil })
    }

    @Test func snapshotsFillGapsAndRestoreOnlyEarlierAuthorship() throws {
        var long = page(other)
        long.body = String(repeating: "x", count: 20_000)
        let original = try read([event(page(id)), event(long)])
        let chunks = try original.snapshots()
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.utf8.count <= 24_000 })
        let snapshot = chunks.map { SharedRoomEvent.post(id: UUID().uuidString, sender: "ana", date: now, body: $0) }
        let edit = try event(page(id, title: "New hours"), "priya", later: true)
        let gap = SharedRoomEvent.unreadable(id: "missing", sender: "sam", date: now)
        let wiki = read([gap, edit] + snapshot)
        #expect(!wiki.hasUnreadable)
        #expect(wiki.pages[other] == original.pages[other])
        #expect(wiki.pages[id]?.author == "sam")
        #expect(wiki.pages[id]?.title == "New hours")
        #expect(read(snapshot + [gap]).hasUnreadable)
        #expect(read(Array(snapshot.dropLast())).hasUnreadable)
        #expect(read(chunks.map { .post(id: "copy", sender: "sam", date: now, body: $0) }).pages.isEmpty)
        let removed = try event(WikiPost(kind: .removePage, id: id), "ana")
        #expect(read([removed] + snapshot).pages[id] == nil)
        let invalid = WikiPost(kind: .contentSnapshot, id: UUID(), part: 1, parts: 1, chunk: Data("{}".utf8))
        let bad = try read([event(invalid, "ana")])
        #expect(bad.hasUnreadable)
    }

    @MainActor @Test func setupOnceWithSeparateRostersAndBindings() async throws {
        let rooms = FakeRooms()
        let room = try await rooms.create(.group, inviting: ["ana": 75, "sam": 50, "lee": 10])
        try await rooms.post(GroupPost.group(name: "Studio", template: .empty, showStatus: false).encoded(), to: room)
        let owner = GroupsModel(rooms: rooms)
        await owner.load()
        let old = try #require(owner.group(room))
        await owner.setUpWiki(in: old)
        await owner.setUpWiki(in: old)
        let group = try #require(owner.group(room))
        #expect(group.channels.map(\.kind) == [.wiki, .adminWiki])
        let shared = try #require(group.channels.first)
        let admins = try #require(group.channels.last)
        #expect(rooms.rooms[shared.room]?.levels == ["sam": 50, "ana": 75])
        #expect(rooms.rooms[admins.room]?.levels == ["ana": 75])
        // A listing alone can't turn a private room into a member channel.
        try await rooms.post(GroupPost.channel(admins.room, name: "chat", order: 1).encoded(), to: room)
        await owner.load()
        let changed = try #require(owner.group(room))
        #expect(!owner.channels(of: changed).contains { $0.room == admins.room })
        #expect(owner.wikis[admins.room] == nil)
    }

    @MainActor @Test func failedAdminInviteRollsBackPromotionAndRemovalClearsCache() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let admins = try #require(group.channels.first { $0.kind == .adminWiki })
        #expect(await owner.invite("sam", as: .member, to: group))
        rooms.me = "sam"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        #expect(!member.wikis.isEmpty)
        rooms.me = "mckay"
        await owner.load()
        let sam = try #require(owner.group(room)?.members.first { $0.username == "sam" })
        rooms.failInvite = [admins.room]
        #expect(await owner.setRole(.admin, for: sam, in: group) == false)
        #expect(owner.group(room)?.role(of: "sam") == .member)
        #expect(rooms.rooms[admins.room]?.invited.isEmpty == true)
        #expect(await owner.remove(sam, from: group))
        rooms.me = "sam"
        await member.load()
        #expect(member.wikis.isEmpty)
    }

    @MainActor @Test func accessMovesAndAdminMembership() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let shared = try #require(group.channels.first { $0.kind == .wiki })
        let admins = try #require(group.channels.first { $0.kind == .adminWiki })
        #expect(await owner.invite("sam", as: .member, to: group))
        #expect(rooms.rooms[admins.room]?.invited.isEmpty == true)
        try await owner.send(page(other), in: group, channel: shared)
        rooms.post(try page(id, parent: other).encoded(), to: shared.room, as: "sam")
        try await owner.send(page(id, title: "Updated"), in: group, channel: shared)
        try await owner.changeAccess(id, in: group, from: shared)
        #expect(owner.wikis[shared.room]?.pages[id] == nil)
        let copy = try #require(owner.wikis[admins.room]?.pages.values.first)
        #expect(copy.title == "Updated")
        rooms.me = "sam"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        #expect(member.wikis[admins.room] == nil)
        #expect(member.wikis[shared.room]?.pages[id] == nil)
        rooms.me = "mckay"
        await owner.load()
        let sam = try #require(owner.group(room)?.members.first { $0.username == "sam" })
        #expect(await owner.setRole(.admin, for: sam, in: group))
        #expect(rooms.rooms[admins.room]?.levels["sam"] == 75)
        rooms.me = "sam"
        await member.load()
        #expect(member.wikis[admins.room]?.pages[copy.id] == copy)
        rooms.me = "mckay"
        #expect(await owner.setRole(.member, for: sam, in: group))
        rooms.me = "sam"
        await member.load()
        #expect(rooms.membership(in: admins.room) == .left)
        #expect(member.wikis[admins.room] == nil)
        rooms.me = "mckay"
        try await owner.changeAccess(copy.id, in: group, from: admins)
        #expect(owner.wikis[admins.room]?.pages.isEmpty == true)
        let returned = try #require(owner.wikis[shared.room]?.pages.values.first { $0.id != other })
        #expect(returned.id != id)
        #expect(returned.author == "sam")
        #expect(returned.parent == other)
        #expect(returned.title == "Updated")
        #expect(returned.body == copy.body)
        rooms.me = "sam"
        await member.load()
        #expect(member.wikis[shared.room]?.pages[returned.id] == returned)
        try await member.send(WikiPost(kind: .movePage, id: returned.id, order: 5), in: group, channel: shared)
        #expect(member.wikis[shared.room]?.pages[returned.id]?.order == 5)
        try await member.send(WikiPost(kind: .removePage, id: returned.id), in: group, channel: shared)
        #expect(member.wikis[shared.room]?.pages[returned.id] == nil)
        #expect(await member.leave(group))
        #expect(member.wikis.isEmpty)
        await owner.closeCalendar()
        #expect(owner.wikis.isEmpty)
    }

    @Test("Two-user live: edit, restrict, promote, demote and republish", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}
