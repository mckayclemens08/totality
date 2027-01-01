import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Forum topics, replies and calendar answers approved while offline: sealed here, then sent once.
@MainActor
@Suite(ScratchFolder()) struct GroupsOutboxTests {
    let rooms = FakeRooms()
    let base = ScratchFolder.root.appending(path: UUID().uuidString)
    let cache = ScratchFolder.root.appending(path: UUID().uuidString)
    let key = try! ContentRootKey.generate()
    let account = UUID()
    let network = Network()

    final class Network { var down = false }

    struct Scene {
        var room: String
        var forum: String
        var calendar: String
        var topic: UUID
        var event: UUID
    }

    private func open(_ account: UUID) -> GroupsModel {
        let model = GroupsModel(rooms: rooms, accountID: account, cacheRoot: cache)
        model.snapshotStore = .encrypted(rootKey: key, account: account.uuidString, baseDirectory: base)
        model.isNetworkDown = { [network] in network.down }
        return model
    }

    /// Ana's group with a topic and an event, read by Sam as a member, then closed.
    private func scene() async throws -> Scene {
        rooms.me = "ana"
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .workplace, showStatus: false))
        await owner.load()
        await owner.setUpForum(in: try #require(owner.group(room)))
        await owner.setUpCalendar(in: try #require(owner.group(room)))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("sam", as: .member, to: group))
        let topic = UUID(), event = UUID()
        try await owner.send(ForumPost(kind: .topic, id: topic, title: "Office hours", tags: [], body: "Open until six."), in: group)
        _ = try await owner.calendar(in: group)
        await owner.load()
        _ = try? await owner.calendar(in: group)
        owner.calendars[room] = try await owner.calendar(in: group)
        try await owner.send(CalendarPost(kind: .event, id: event, title: "Climb night", start: .now.addingTimeInterval(3600),
                                          end: .now.addingTimeInterval(7200), allDay: false, askAnswers: true), in: group)
        rooms.me = "sam"
        let member = open(account)
        await member.load()
        await member.accept(try #require(member.invites.first))
        let joined = try #require(member.group(room))
        _ = try await member.forum(in: joined)
        member.calendars[room] = try await member.calendar(in: joined)
        member.updateSaved()
        await member.savingSaved?.value
        await member.closeCalendar()
        return Scene(room: room, forum: try #require(joined.channels.first { $0.kind == .forum }?.room),
                     calendar: try #require(joined.channels.first { $0.kind == .calendar }?.room), topic: topic, event: event)
    }

    private func offline() {
        network.down = true
        rooms.unavailableReason = "Offline"
    }

    private func online() {
        network.down = false
        rooms.unavailableReason = nil
    }

    private func bodies(_ room: String, _ text: String) -> Int {
        rooms.rooms[room]?.timeline.filter {
            guard case .post(_, _, _, let body) = $0 else { return false }
            return body.contains(text)
        }.count ?? 0
    }

    private func reopened(_ model: GroupsModel) async -> GroupsModel {
        await model.closeCalendar()
        let next = open(account)
        await next.restoreSaved()
        return next
    }

    private func reply(_ text: String, to topic: UUID) -> ForumPost {
        ForumPost(kind: .reply, id: UUID(), topic: topic, body: text)
    }

    @Test func waitsSealedShowsAtOnceAndGoesOnceTwiceOver() async throws {
        let scene = try await scene()
        for round in 1...2 {
            offline()
            var model = open(account)
            await model.load()
            let saved = try #require(model.savedGroup(scene.room))
            #expect(model.canWrite(.forum, in: saved))
            let topic = ForumPost(kind: .topic, id: UUID(), title: "Secret topic \(round)", tags: [], body: "Quiet words")
            #expect(try await model.submit(topic, in: saved))
            #expect(try await model.submit(topic, in: saved), "A second tap is the same post")
            #expect(try await model.submit(reply("Under it \(round)", to: try #require(topic.id)), in: saved))
            #expect(try await model.submit(reply("Count me \(round)", to: scene.topic), in: saved))
            #expect(try await model.answerEvent(.maybe, to: scene.event, in: saved))
            #expect(try await model.answerEvent(.going, to: scene.event, in: saved), "The later answer replaces the earlier")
            #expect(model.outboxItems.count == 4)
            let forum = try #require(model.withWaiting(model.savedForum(of: saved), in: saved))
            #expect(forum.items[try #require(topic.id)]?.title == "Secret topic \(round)")
            #expect(model.shownCalendar(of: saved)?.items[scene.event]?.answers["sam"] == .going)
            #expect(model.isWaitingPost(try #require(topic.id)) && model.isWaitingAnswer(scene.event, in: saved))
            let files = try FileManager.default.subpathsOfDirectory(atPath: base.path).map { base.appending(path: $0) }
            for data in files.compactMap({ try? Data(contentsOf: $0) }) {
                #expect(data.range(of: Data("Quiet".utf8)) == nil)
            }
            model = await reopened(model)
            #expect(model.outboxItems.count == 4)
            online()
            await model.drainWaiting()
            await model.drainWaiting()
            #expect(model.outboxItems.isEmpty, "\(model.notice ?? "")")
            #expect(bodies(scene.forum, "Secret topic \(round)") == 1)
            #expect(bodies(scene.forum, "Under it \(round)") == 1)
            #expect(bodies(scene.forum, "Count me \(round)") == 1)
            #expect(bodies(scene.calendar, "\"rsvp\"") == round)
            #expect(bodies(scene.calendar, "maybe") == 0)
            await model.closeCalendar()
        }
    }

    @Test func aLostAnswerIsNeverSentAgainEvenAfterClosing() async throws {
        let scene = try await scene()
        var model = open(account)
        await model.load()
        rooms.loseNextReply = true
        #expect(try await model.submit(reply("Only once", to: scene.topic), in: try #require(model.group(scene.room))))
        #expect(model.outboxItems.count == 1)
        model = await reopened(model)
        rooms.loseNextReply = false
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty)
        #expect(bodies(scene.forum, "Only once") == 1)
    }

    @Test func closedBeforeTheSendGoesOnTheNextRun() async throws {
        let scene = try await scene()
        offline()
        var model = open(account)
        await model.load()
        try await model.submit(reply("Halfway", to: scene.topic), in: try #require(model.savedGroup(scene.room)))
        online()
        rooms.postsLeft = 0
        await model.drainWaiting()
        #expect(model.outboxItems.count == 1 && bodies(scene.forum, "Halfway") == 0)
        rooms.postsLeft = nil
        model = await reopened(model)
        await model.drainWaiting()
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty && bodies(scene.forum, "Halfway") == 1)
    }

    @Test func someoneRemovedBeforeItGoesKeepsTheWordsAndSendsNothing() async throws {
        let scene = try await scene()
        offline()
        var model = open(account)
        await model.load()
        let saved = try #require(model.savedGroup(scene.room))
        try await model.submit(reply("Too late", to: scene.topic), in: saved)
        try await model.answerEvent(.going, to: scene.event, in: saved)
        online()
        // Ana takes Sam out of every room.
        for room in [scene.room, scene.forum, scene.calendar] {
            rooms.rooms[room]?.joined.remove("sam")
        }
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty)
        #expect(model.notice == "You can’t post in Studio North any more.")
        #expect(bodies(scene.forum, "Too late") == 0 && bodies(scene.calendar, "rsvp") == 0)
        model = await reopened(model)
        #expect(model.returnedDrafts.map(\.body) == ["Too late"])
        await model.drainWaiting()
        #expect(bodies(scene.forum, "Too late") == 0)
    }

    @Test func aMemberMadeAGuestOrALockedTopicIsRefusedOnce() async throws {
        let scene = try await scene()
        offline()
        let model = open(account)
        await model.load()
        let saved = try #require(model.savedGroup(scene.room))
        try await model.submit(reply("Locked out", to: scene.topic), in: saved)
        online()
        rooms.post(try ForumPost(kind: .lock, topic: scene.topic, locked: true).encoded(), to: scene.forum, as: "ana")
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty && bodies(scene.forum, "Locked out") == 0)
        #expect(model.returnedDraft(in: saved, topic: scene.topic)?.body == "Locked out")

        offline()
        let again = open(account)
        await again.load()
        try await again.submit(ForumPost(kind: .topic, id: UUID(), title: "As a guest", tags: [], body: ""),
                               in: try #require(again.savedGroup(scene.room)))
        online()
        rooms.me = "ana"
        let owner = GroupsModel(rooms: rooms)
        await owner.load()
        let group = try #require(owner.group(scene.room))
        #expect(await owner.setRole(.guest, for: try #require(group.members.first { $0.username == "sam" }), in: group))
        rooms.me = "sam"
        await again.drainWaiting()
        #expect(again.outboxItems.isEmpty && bodies(scene.forum, "As a guest") == 0)
        #expect(again.returnedDrafts.contains { $0.title == "As a guest" && $0.topic == nil })
    }

    @Test func cancelKeepsADraftAndAnotherAccountSeesNeither() async throws {
        let scene = try await scene()
        offline()
        let model = open(account)
        await model.load()
        let saved = try #require(model.savedGroup(scene.room))
        try await model.submit(reply("Changed my mind", to: scene.topic), in: saved)
        await model.cancelOutbox(try #require(model.outboxItems.first).id)
        #expect(model.outboxItems.isEmpty)
        let kept = try #require(model.returnedDraft(in: saved, topic: scene.topic))
        #expect(kept.body == "Changed my mind")
        try await model.submit(reply("Still here", to: scene.topic), in: saved)

        let other = open(UUID())
        await other.restoreSaved()
        #expect(other.outboxItems.isEmpty && other.returnedDrafts.isEmpty)

        await model.dropDraft(kept.id)
        let next = await reopened(model)
        #expect(next.returnedDrafts.isEmpty && next.outboxItems.count == 1)
        // Sign-out takes what's waiting with it.
        next.eraseSaved()
        #expect(next.outboxItems.isEmpty)
        for _ in 0..<100 where await SavedSnapshotStore.encrypted(rootKey: key, account: account.uuidString, baseDirectory: base)
            .load(GroupsOutboxFile.self, key: GroupsOutboxFile.key) != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        online()
        let after = await reopened(next)
        await after.drainWaiting()
        #expect(after.outboxItems.isEmpty && bodies(scene.forum, "Still here") == 0)
    }
}
