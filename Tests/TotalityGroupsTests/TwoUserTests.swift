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
