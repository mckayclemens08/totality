import Foundation
import Testing
@testable import TotalityGroups

@MainActor
@Suite struct ChannelsAndForumTests {
    @Test func emptyTabsAreHiddenButTheOpenOneStays() {
        #expect(GroupView.shownTabs(docs: false, calendar: true, forum: false, agents: false, open: "Chat") == ["Chat", "Calendar"])
        #expect(GroupView.shownTabs(docs: false, calendar: false, forum: false, agents: false, open: "Forum") == ["Chat", "Forum"])
        #expect(GroupView.shownTabs(docs: true, calendar: true, forum: true, agents: true, open: "Chat")
                == ["Chat", "Docs", "Calendar", "Forum", "Agents"])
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
@Suite struct ChannelsAndForumTwoUserTests {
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
}
