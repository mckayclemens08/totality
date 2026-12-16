import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite struct ForumTwoUserTests {
    @Test("Member posts a topic, admin marks the answer, member sees it")
    func markedAnswer() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .admin, to: #require(owner.group(room))))
        rooms.me = "ana"
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        await admin.accept(try #require(admin.invites.first))
        let group = try #require(admin.group(room))
        let earlier = UUID()
        try await admin.send(ForumPost(kind: .topic, id: earlier, title: "Office hours", tags: [], body: "Open until six."), in: group)
        #expect(await admin.invite("sam", as: .member, to: group))
        let channel = try #require(group.channels.first { $0.kind == .forum })
        let history = try await rooms.history(of: channel.room)
        let snapshot = history.events.compactMap { event -> ForumPost? in
            guard case .post(_, _, _, let body) = event else { return nil }
            return ForumPost.decode(body)
        }.last
        let data = try #require(snapshot?.chunk)
        #expect(snapshot?.parts == 1)
        #expect(try JSONDecoder().decode([Forum.Item].self, from: data).first?.id == earlier)
        rooms.me = "sam"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))
        let joined = try #require(member.group(room))
        let topic = UUID(), reply = UUID()
        try await member.send(ForumPost(kind: .topic, id: topic, title: "When do we meet?", tags: [], body: ""), in: joined)
        rooms.me = "ana"
        try await admin.send(ForumPost(kind: .reply, id: reply, topic: topic, body: "Friday at noon."), in: group)
        try await admin.send(ForumPost(kind: .answer, topic: topic, reply: reply), in: group)
        rooms.me = "sam"
        let forum = try await member.forum(in: joined)
        #expect(forum.items[topic]?.answer == reply)
        #expect(forum.items[topic]?.markedBy == "ana")
        #expect(forum.items[reply]?.body == "Friday at noon.")
    }

    @Test("Two-user live: member posts a topic, admin marks the answer, member sees it",
          .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

@MainActor
@Suite struct RemovalTwoUserTests {
    @Test func kickUsesCachedNameAndDismissalBelongsToOneAccount() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .member, to: #require(owner.group(room))))
        rooms.me = "ana"
        try await rooms.accept(room)
        let account = UUID(), other = UUID()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            for id in [account, other] {
                try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "group-names-\(id.uuidString).json"))
            }
        }
        func open(_ id: UUID) async -> GroupsModel {
            let model = GroupsModel(rooms: rooms, defaults: defaults, accountID: id)
            await model.load()
            return model
        }
        let member = await open(account)
        let second = await open(other)
        rooms.me = "mckay"
        try await rooms.remove("ana", from: room)
        rooms.me = "ana"
        rooms.rooms[room]?.timeline = []
        rooms.historyReads = []
        await member.load()
        await member.load()
        #expect(member.removals.map(\.name) == ["Studio North"])
        let reopened = await open(account)
        let card = try #require(reopened.removals.first)
        #expect(card.name == "Studio North")
        #expect(!rooms.historyReads.contains(room))
        reopened.dismiss(card)
        #expect(reopened.removals.isEmpty)
        // Replay the same event from a model that still holds the earlier cache.
        await member.load()
        #expect(member.removals.isEmpty)
        await second.load()
        #expect(second.removals.map(\.name) == ["Studio North"])
        #expect(await open(account).removals.isEmpty)
    }

    @Test func missingStateWaitsForEvidenceAndOwnLeaveIsSilent() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Book club", template: .empty, showStatus: false))
        try await rooms.leave(room)
        rooms.changes[rooms.me] = nil
        await model.load()
        #expect(model.removals.isEmpty)
        rooms.changes[rooms.me] = [room: .banned(by: "sam", eventID: "ban")]
        await model.load()
        #expect(model.removals.map(\.name) == ["Book club"])
        rooms.rooms[room]?.joined.insert(rooms.me)
        await model.load()
        #expect(model.removals.isEmpty)
        try await rooms.leave(room)
        await model.load()
        #expect(model.removals.isEmpty)
    }
}
