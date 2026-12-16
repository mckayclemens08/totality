import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

struct ForumTests {
    let first = UUID(), second = UUID(), reply = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let roles = SharedRoomEvent.roles(["sam": 50, "priya": 50, "ana": 75, "lee": 10])

    private func read(_ events: [SharedRoomEvent], restricted: Bool = false, encrypted: Bool = true) -> Forum {
        var group = Group(room: "!studio", name: "Studio", template: .empty, showStatus: false, channels: [], members: [])
        group.adminTags = restricted
        let history = SharedRoomHistory(events: [roles] + events, members: [], isEncrypted: encrypted)
        return Forum.reading(history: history, group: group)
    }

    private func post(_ p: ForumPost, _ sender: String = "sam", days: Int = 0) throws -> SharedRoomEvent {
        .post(id: UUID().uuidString, sender: sender, date: now.addingTimeInterval(-Double(days) * 86_400), body: try p.encoded())
    }

    private func question(_ id: UUID, tags: [String] = ["Legal"]) -> ForumPost {
        ForumPost(kind: .topic, id: id, title: "Who signs the lease?", tags: tags, body: "Is one signature enough?")
    }

    private func response(_ topic: UUID, _ id: UUID, parent: UUID? = nil) -> ForumPost {
        ForumPost(kind: .reply, id: id, topic: topic, parent: parent, body: "Both partners should sign.")
    }

    @Test func oldChannelsAndSnapshotsAreText() throws {
        let channel = #"{"v":1,"kind":"channel","room":"!chat","name":"chat","order":0}"#
        let snapshot = #"{"v":1,"kind":"snapshot","name":"Club","template":"club","entries":[{"room":"!chat","name":"chat","order":0,"retired":false}]}"#
        #expect(GroupPost.decode(channel)?.channelKind == .text)
        #expect(GroupPost.decode(snapshot)?.entries?.first?.channelKind == .text)
        for kind in [ChannelKind.text, .forum, .calendar, .wiki, .adminWiki, .voice] {
            let body = try GroupPost.channel("!room", name: "chat", order: 0, channelKind: kind).encoded()
            #expect(GroupPost.decode(body)?.channelKind == kind)
        }
    }

    @Test func parsingAndLimits() throws {
        var p = question(first)
        p.title = String(repeating: "A", count: 120)
        p.tags = ["Lease", "Studio", String(repeating: "B", count: 24)]
        p.body = String(repeating: "C", count: 20_000)
        let body = try p.encoded()
        #expect(ForumPost.decode(body) == p)
        #expect(ForumPost.decode(body + String(repeating: " ", count: 65_537)) == nil)
        #expect(ForumPost.decode(#"{"v":1,"kind":"topic","id":"bad"}"#) == nil)
        #expect(ForumPost.decode(#"{"v":1,"kind":"lock"}"#) == nil)
        func rejected(_ change: (inout ForumPost) -> Void) throws {
            var copy = p
            change(&copy)
            let raw = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
            #expect(ForumPost.decode(raw) == nil)
        }
        try rejected { $0.v = 2 }
        try rejected { $0.title = " " }
        try rejected { $0.title?.append("A") }
        try rejected { $0.tags?.append("Work") }
        try rejected { $0.tags?[2].append("B") }
        try rejected { $0.body?.append("C") }
        try rejected { $0.body = String(repeating: "🌱", count: 20_000) }
    }

    @Test func identityRolesAndEncryption() throws {
        let events = try [
            post(question(first), "lee"), post(question(first), "unknown"), post(question(first)),
            post(question(first), "ana"), post(response(first, first), "priya"),
            post(response(first, reply), "lee"), post(response(first, reply), "priya"),
            post(ForumPost(kind: .edit, id: first, body: "Replaced"), "ana"),
            post(ForumPost(kind: .edit, id: reply, body: "Replaced")),
            post(ForumPost(kind: .edit, id: reply, body: "Two signatures."), "priya"),
            post(ForumPost(kind: .lock, topic: first, locked: true), "priya"),
            post(ForumPost(kind: .remove, id: reply)),
            .roles(["sam": 10, "ana": 50, "priya": 75]),
            post(ForumPost(kind: .remove, id: first), "ana"),
            post(ForumPost(kind: .edit, id: first, body: "Replaced")),
            post(ForumPost(kind: .answer, topic: first, reply: reply), "priya"),
        ]
        #expect(read(events, encrypted: false).items.isEmpty)
        let forum = read(events)
        #expect(forum.items[first]?.author == "sam")
        #expect(forum.items[first]?.body == question(first).body)
        #expect(forum.items[first]?.markedBy == "priya")
        #expect(forum.items[reply]?.body == "Two signatures.")
        #expect(forum.items[reply]?.edited == true)
    }

    @Test func lockIntervalAndAnswerRights() throws {
        let blocked = UUID()
        let answer = ForumPost(kind: .answer, topic: first, reply: reply)
        var events = try [
            post(question(first)), post(response(first, reply), "priya"), post(answer, "priya"),
            post(ForumPost(kind: .lock, topic: first, locked: true), "ana"),
            post(ForumPost(kind: .lock, topic: first, locked: false), "priya"),
            post(response(first, blocked), "ana"), post(answer),
            post(ForumPost(kind: .edit, id: first, body: "Changed")),
            post(ForumPost(kind: .edit, id: reply, body: "Changed"), "priya"),
        ]
        let locked = read(events)
        #expect(locked.items[first]?.lockedBy == "ana")
        #expect(locked.items[first]?.answer == nil)
        #expect(locked.items[blocked] == nil)
        let edited = locked.items.values.contains { $0.edited }
        #expect(!edited)
        events += try [post(ForumPost(kind: .lock, topic: first, locked: false)), post(answer), post(response(first, blocked))]
        #expect(read(events).items[first]?.answer == reply)
        #expect(read(events).items[blocked] != nil)
        events.append(try post(ForumPost(kind: .answer, topic: first), "ana"))
        #expect(read(events).items[first]?.answer == nil)
    }

    @Test func liveParentsAndAnswersStayInTheirTopic() throws {
        let child = UUID(), grandchild = UUID(), foreign = UUID(), orphan = UUID()
        var events = try [
            post(response(first, UUID())), post(question(first)), post(question(second)),
            post(response(first, reply)), post(response(first, child, parent: reply)),
            post(response(first, grandchild, parent: child)), post(response(second, foreign)),
            post(response(second, UUID(), parent: reply)), post(response(first, orphan, parent: UUID())),
            post(ForumPost(kind: .answer, topic: first, reply: grandchild)),
            post(ForumPost(kind: .answer, topic: first, reply: foreign), "ana"),
        ]
        let forum = read(events)
        // The reply naming a parent never seen here shows at the top level (its parent may have been redacted).
        #expect(forum.items.count == 7)
        #expect(forum.items[grandchild]?.parent == reply)
        let topic = try #require(forum.items[first])
        #expect(forum.replies(to: topic).map(\.id) == [grandchild, reply, child, orphan])
        events += try [post(ForumPost(kind: .remove, id: grandchild), "ana"),
                       post(ForumPost(kind: .answer, topic: first, reply: grandchild)),
                       post(response(first, UUID(), parent: grandchild))]
        #expect(read(events).items[first]?.answer == nil)
        #expect(read(events).items.count == 6)
        events += try [post(ForumPost(kind: .remove, id: first)), post(question(first)), post(question(reply)), post(response(first, UUID()))]
        #expect(Set(read(events).items.keys) == [second, foreign])
    }

    @Test func tagsRequireAnEarlierAdminUse() throws {
        let events = try [
            post(question(first)), post(question(second), "ana"),
            post(ForumPost(kind: .edit, id: first, tags: ["LeGaL", "Travel"])),
        ]
        #expect(read(Array(events.prefix(1)), restricted: true).items[first]?.tags == [])
        #expect(read(events, restricted: true).items[first]?.tags == ["LeGaL"])
        #expect(read(events).items[first]?.tags == ["LeGaL", "Travel"])
    }

    @Test func filtersAndRecentPopularity() throws {
        let forum = try read([
            post(question(first, tags: ["Legal", "Studio"]), days: 25), post(question(second), days: 19),
            post(response(first, reply), days: 14), post(response(second, UUID()), days: 15),
            post(response(second, UUID()), days: 16), post(ForumPost(kind: .answer, topic: first, reply: reply)),
        ])
        #expect(forum.topics(.popular, tags: [], now: now).map(\.id) == [first, second])
        #expect(forum.topics(.new, tags: []).map(\.id) == [second, first])
        #expect(forum.topics(.new, tags: ["LEGAL", "studio"]).map(\.id) == [first])
        #expect(forum.topics(.unanswered, tags: ["legal"]).map(\.id) == [second])
    }

    @Test func unknownRemovalsBlockOnlyTheirOwnID() throws {
        let remove = ForumPost(kind: .remove, id: reply)
        let creation = try post(response(first, reply))
        let topic = try post(question(first))
        let snapshot = try read([topic, creation]).snapshots().map {
            SharedRoomEvent.post(id: UUID().uuidString, sender: "ana", date: now, body: $0)
        }
        let blocked = try read([post(remove, "ana"), topic, creation, post(question(reply))] + snapshot)
        #expect(Set(blocked.items.keys) == [first])
        // A member's removal of an item not yet seen can't hide someone else's item from a late joiner.
        let early = try read([post(remove, "priya"), topic, creation] + snapshot)
        #expect(early.items[reply]?.author == "sam")
        let ownEarly = try read([post(remove), topic, creation])
        #expect(ownEarly.items[reply] == nil)
        let guest = try read([post(remove, "lee"), topic, creation])
        #expect(guest.items[reply] != nil)
        let unauthorized = try read([topic, creation, post(remove, "priya")])
        #expect(unauthorized.items[reply] != nil)
    }

    @Test func repliesUnderARedactedParentStayVisible() throws {
        let child = UUID()
        // The parent's creation was redacted after its removal, so replay never sees it.
        let forum = try read([post(question(first)), post(response(first, child, parent: reply)),
                              post(ForumPost(kind: .remove, id: reply), "ana")])
        #expect(forum.items[child]?.parent == nil)
        #expect(forum.items[child]?.topic == first)
    }

    @Test func aCompleteSnapshotDoesNotHideAnotherPendingOneOrLaterGaps() throws {
        var large = question(first)
        large.body = String(repeating: "a", count: 19_000)
        let original = try read([post(large)])
        func chunks() throws -> [SharedRoomEvent] {
            try original.snapshots().map { .post(id: UUID().uuidString, sender: "ana", date: now, body: $0) }
        }
        let gap = SharedRoomEvent.unreadable(id: "missing", sender: "sam", date: now)
        let complete = try chunks(), other = try chunks()
        #expect(read([gap] + complete + [other[0]]).hasUnreadable)
        #expect(read([gap] + complete + [gap]).hasUnreadable)
        #expect(!read([gap] + complete).hasUnreadable)
    }

    @Test func onlyACompleteValidatedSnapshotResolvesUnreadableHistory() throws {
        var large = question(first)
        large.body = String(repeating: "a", count: 19_000)
        let original = try read([post(large)])
        func snapshot() throws -> [SharedRoomEvent] {
            let bodies = try original.snapshots()
            #expect(bodies.count > 1)
            #expect(bodies.allSatisfy { $0.utf8.count <= 24_000 })
            return bodies.map {
                .post(id: UUID().uuidString, sender: "ana", date: now, body: $0)
            }
        }
        let gap = SharedRoomEvent.unreadable(id: "missing", sender: "sam", date: now)
        let chunks = try snapshot()
        let other = try snapshot()
        let start = try #require(chunks.first)
        let incomplete = read([gap, start, start] + Array(other.dropFirst()))
        #expect(incomplete.hasUnreadable)
        #expect(incomplete.items.isEmpty)
        let last = try #require(chunks.last)
        let restored = read([gap, last, last] + Array(chunks.dropLast().reversed()))
        #expect(!restored.hasUnreadable)
        #expect(restored.items == original.items)
        #expect(read([gap] + chunks + [gap] + chunks).hasUnreadable)

        var invalid = try #require(original.items[first])
        invalid.title = ""
        invalid.body = "Is one signature enough?"
        let data = try JSONEncoder().encode([invalid])
        let bad = ForumPost(kind: .contentSnapshot, id: UUID(), part: 1, parts: 1, chunk: data)
        let rejected = try read([gap, post(bad, "ana")])
        #expect(rejected.hasUnreadable)
        #expect(rejected.items.isEmpty)
    }

    @Test func pinnedAnswerKeepsItsChildrenTogether() throws {
        let answer = UUID(), child = UUID(), other = UUID()
        let forum = try read([
            post(question(first)), post(response(first, reply)), post(response(first, answer)),
            post(response(first, other, parent: reply)), post(response(first, child, parent: answer)),
            post(ForumPost(kind: .answer, topic: first, reply: answer)),
        ])
        let topic = try #require(forum.items[first])
        #expect(forum.replies(to: topic).map(\.id) == [answer, child, reply, other])
    }

    @Test func draftClearsOnlyWhenReloadContainsTheSentReply() throws {
        let before = try [post(question(first)), post(response(first, reply))]
        let sent = response(first, second, parent: reply)
        var draft = Forum.ReplyDraft(text: try #require(sent.body), parent: read(before).items[reply])
        let locked = try read(before + [post(ForumPost(kind: .lock, topic: first, locked: true)), post(sent)])
        let lockedProblem = draft.confirm(sent, in: locked)
        #expect(lockedProblem == "Your reply wasn't added: the topic is locked.")
        #expect(draft.text == sent.body)
        #expect(draft.parent?.id == reply)
        let removed = try read(before + [post(ForumPost(kind: .remove, id: reply)), post(sent)])
        let removedProblem = draft.confirm(sent, in: removed)
        #expect(removedProblem == "Your reply wasn't added: the reply you responded to was removed.")
        #expect(draft.text == sent.body)
        let accepted = try read(before + [post(sent)])
        let problem = draft.confirm(sent, in: accepted)
        #expect(problem == nil)
        #expect(draft.text.isEmpty)
        #expect(draft.parent == nil)
    }

    @Test func snapshotsFillOnlyUnknownItemsAndPreserveAuthorship() throws {
        var large = question(first)
        large.body = String(repeating: "a", count: 20_000)
        let original = try read([post(large), post(response(first, reply), "priya"),
                                 post(ForumPost(kind: .answer, topic: first, reply: reply), "ana"),
                                 post(ForumPost(kind: .lock, topic: first, locked: true))])
        let chunks = try original.snapshots()
        #expect(chunks.count > 1)
        let decoded = chunks.compactMap { ForumPost.decode($0) }
        #expect(decoded.compactMap(\.part) == Array(1...chunks.count))
        #expect(Set(decoded.compactMap(\.id)).count == 1)
        for chunk in chunks {
            #expect(chunk.utf8.count <= 24_000)
            #expect(ForumPost.decode(chunk)?.parts == chunks.count)
        }
        let snapshots = chunks.map { SharedRoomEvent.post(id: UUID().uuidString, sender: "ana", date: .now, body: $0) }
        #expect(read(snapshots).items == original.items)
        #expect(read(chunks.map { .post(id: "1", sender: "sam", date: .now, body: $0) }).items.isEmpty)
        let locked = try read([post(question(first)), post(ForumPost(kind: .lock, topic: first, locked: true))] + snapshots)
        #expect(locked.items[reply] == nil)
        let known = try read([post(question(first), "priya")] + snapshots)
        #expect(known.items[first]?.author == "priya")
        #expect(known.items[first]?.lockedBy == nil)
        #expect(known.items[reply]?.author == "priya")
        let removed = try read([post(question(first)), post(ForumPost(kind: .remove, id: first))] + snapshots)
        #expect(removed.items.isEmpty)
        let changed = try read(snapshots + [post(ForumPost(kind: .lock, topic: first, locked: false)),
                                             post(ForumPost(kind: .edit, id: reply, body: "Both."), "priya")])
        #expect(changed.items[reply]?.body == "Both.")
    }
}

@MainActor
struct ForumRoomTests {
    @Test func onlyTheOwnerCanSetUpAnOlderGroupOnce() async throws {
        let rooms = FakeRooms()
        let room = try await rooms.create(.group, inviting: ["ana": 75, "sam": 50, "lee": 10])
        try await rooms.post(GroupPost.group(name: "Studio", template: .empty, showStatus: false).encoded(), to: room)
        rooms.me = "ana"
        try await rooms.accept(room)
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        await admin.setUpForum(in: try #require(admin.group(room)))
        #expect(rooms.rooms.count == 1)
        rooms.me = "mckay"
        let owner = GroupsModel(rooms: rooms)
        await owner.load()
        let before = try #require(owner.group(room))
        await owner.setUpForum(in: before)
        await owner.setUpForum(in: before)
        let group = try #require(owner.group(room))
        let forum = try #require(owner.channels(of: group).first)
        #expect(forum.kind == .forum)
        #expect(rooms.rooms.count == 2)
        #expect(rooms.rooms[forum.room]?.levels == ["ana": 75, "sam": 50])
        let history = try await rooms.history(of: forum.room)
        #expect(Group.binding(history, to: room, owner: group.owner) == .bound)
        let snapshot = try GroupPost.snapshot(of: group).encoded()
        #expect(GroupPost.decode(snapshot)?.entries?.first?.channelKind == .forum)
    }

    @Test func deletingAQuestionRedactsItsEventsAndReplies() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        let id = UUID()
        try await model.send(ForumPost(kind: .topic, id: id, title: "Who is opening?", tags: [], body: ""), in: group)
        try await model.send(ForumPost(kind: .edit, id: id, body: "Tomorrow morning."), in: group)
        try await model.send(ForumPost(kind: .reply, id: UUID(), topic: id, body: "I can."), in: group)
        try await model.send(ForumPost(kind: .remove, id: id), in: group)
        #expect(rooms.redactions.count == 3)
        let forum = try await model.forum(in: group)
        #expect(forum.items.isEmpty)
    }
}
