import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Two-user verification for Decision A1: X1 replies, X2 invitations, and X3 doc requests travel only through
/// encrypted one-to-one or small-group Messages rooms, never through the group room or group calendar.
@MainActor
@Suite("Private delivery routing (A1)")
struct PrivateDeliveryTwoUserTests {
    private func makeGroupWithCalendar(members: [String]) async throws -> (FakeRooms, GroupsModel, String, GroupChannel) {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let groupRoom = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        let created = try #require(owner.group(groupRoom))
        await owner.setUpCalendar(in: created)
        await owner.load()
        for name in members {
            let live = try #require(owner.group(groupRoom))
            #expect(await owner.invite(name, as: .member, to: live))
        }
        let withCal = try #require(owner.group(groupRoom))
        let calendar = try #require(owner.channels(of: withCal).first { $0.kind == .calendar })
        for name in members {
            rooms.me = name
            try await rooms.accept(groupRoom)
            try await rooms.accept(calendar.room)
        }
        rooms.me = "mckay"
        await owner.load()
        return (rooms, owner, groupRoom, calendar)
    }

    @Test func retryOnlyTheRejectedRecipientAndKeepTheOtherReply() async throws {
        let (rooms, owner, room, calendar) = try await makeGroupWithCalendar(members: ["priya", "jordan"])
        let group = try #require(owner.group(room))
        var attempt = 0
        rooms.beforePost = {
            attempt += 1
            if attempt == 2 { rooms.failPostTo.insert(calendar.room) }
        }
        try await owner.askForUpdate("Who has the permit?", people: ["priya", "jordan"], in: group)
        rooms.beforePost = nil
        rooms.failPostTo.remove(calendar.room)
        let job = try #require(owner.updateJobs(in: group).first)
        #expect(!owner.deliveryFailed(job.id, to: "priya", in: group))
        #expect(owner.deliveryFailed(job.id, to: "jordan", in: group))
        rooms.post(try AgentPost(kind: .upDecline, id: job.id).encoded(), to: calendar.room, as: "priya")
        await owner.load()
        try await owner.retryRequest(job.id, to: "jordan", in: group)
        let updated = try #require(owner.updateJobs(in: group).first)
        #expect(updated.declined == ["priya"])
        #expect(updated.waiting == ["jordan"])
        #expect(!owner.deliveryFailed(job.id, to: "jordan", in: group))
        await #expect(throws: SharedRoomError.notAllowed) {
            try await owner.retryRequest(job.id, to: "jordan", in: group)
        }
    }

    @Test func rejectedTimeRequestCanBeReviewedWithoutRetryingSilence() async throws {
        let (rooms, owner, room, calendar) = try await makeGroupWithCalendar(members: ["priya"])
        let group = try #require(owner.group(room))
        rooms.failPostTo.insert(calendar.room)
        let window = DateInterval(start: Date().addingTimeInterval(3600), duration: 7200)
        try await owner.startAgentJob(title: "Permit review", window: window, minutes: 30,
                                      people: ["priya"], includeMe: false, in: group)
        let job = try #require(owner.agentJobs(in: group).first)
        #expect(owner.deliveryFailed(job.id, to: "priya", in: group))
        rooms.failPostTo.remove(calendar.room)
        try await owner.retryRequest(job.id, to: "priya", in: group)
        #expect(!owner.deliveryFailed(job.id, to: "priya", in: group))
        #expect(owner.agentJobs(in: group).first?.waiting == ["priya"])
    }

    @Test func x1ReplyRoutesPrivatelyAndNeverLeaksToGroup() async throws {
        let (rooms, _, groupRoom, calendar) = try await makeGroupWithCalendar(members: ["priya", "bystander"])

        let jobID = UUID()
        let ask = AgentPost(kind: .upRequest, id: jobID, end: Date().addingTimeInterval(3600), to: ["priya"], text: "Trail status?")
        rooms.post(try ask.encoded(), to: calendar.room, as: "mckay")

        rooms.me = "priya"
        let priya = GroupsModel(rooms: rooms)
        await priya.load()
        let priyaGroup = try #require(priya.group(groupRoom))
        let job = try #require(priya.updateRequests(in: priyaGroup).first { $0.id == jobID })
        let before = rooms.rooms[calendar.room]?.timeline.count
        try await priya.reply(to: job, with: "Upper gate is snowed in.", in: priyaGroup)

        #expect(rooms.rooms[calendar.room]?.timeline.count == before)
        let calBodies = rooms.rooms[calendar.room]?.timeline.compactMap { event -> String? in
            if case .post(_, _, _, let body) = event { return body } else { return nil }
        } ?? []
        #expect(!calBodies.contains { $0.contains("snowed in") })
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].recipients == ["mckay"])
        #expect(rooms.privateMessages[0].title == nil)
        #expect(rooms.privateMessages[0].text.contains("Upper gate is snowed in."))
        // Reloading from group history preserves the answered state so it never reappears as waiting.
        await priya.load()
        let reloaded = try #require(priya.group(groupRoom))
        #expect(priya.updateRequests(in: reloaded).isEmpty)
    }

    @Test func x2InviteRoutesPrivatelyToSelectedPeopleOnly() async throws {
        let (rooms, owner, groupRoom, calendar) = try await makeGroupWithCalendar(members: ["priya", "jordan", "bystander"])

        let start = Date().addingTimeInterval(3600)
        let end = start.addingTimeInterval(7200)
        let jobID = UUID()
        let req = AgentPost.request(id: jobID, title: "Secret Permit Review", start: start, end: end, minutes: 30, to: ["priya", "jordan"])
        rooms.post(try req.encoded(), to: calendar.room, as: "mckay")
        rooms.post(try AgentPost(kind: .fbReply, id: jobID, busy: []).encoded(), to: calendar.room, as: "priya")
        rooms.post(try AgentPost(kind: .fbReply, id: jobID, busy: []).encoded(), to: calendar.room, as: "jordan")

        await owner.load()
        let liveGroup = try #require(owner.group(groupRoom))
        let job = try #require(owner.agentJobs(in: liveGroup).first { $0.id == jobID })
        let slot = try #require(owner.opening(for: job))
        let before = rooms.rooms[calendar.room]?.timeline.count
        // X74: the person changes the draft; only the approved words go, and nobody is asked again.
        var draft = AgentInviteDraft(title: job.title, slot: slot)
        draft.title = "Secret Permit Review at the desk"
        draft.place = "Trailhead Café"
        draft.note = "Bring printed map"
        #expect(owner.isFree(draft.slot, for: job))
        #expect(!owner.isFree(DateInterval(start: end, duration: 1800), for: job), "nobody was asked about later")
        try await owner.sendAgentInvite(job, slot: slot, draft: draft, in: liveGroup)

        #expect(rooms.rooms[calendar.room]?.timeline.count == before)
        let calBodies = rooms.rooms[calendar.room]?.timeline.compactMap { event -> String? in
            if case .post(_, _, _, let body) = event { return body } else { return nil }
        } ?? []
        #expect(!calBodies.contains { $0.contains("fbDone") })
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].recipients == ["jordan", "priya"])
        #expect(rooms.privateMessages[0].title == nil)
        #expect(!rooms.privateMessages[0].recipients.contains("bystander"))
        #expect(rooms.privateMessages[0].text.contains("Secret Permit Review at the desk"))
        #expect(PrivatePost.words(rooms.privateMessages[0].text).hasSuffix("Trailhead Café\nNote: Bring printed map"))
        rooms.me = "priya"
        let recipient = GroupsModel(rooms: rooms)
        await recipient.load()
        #expect(recipient.agentJobs(in: liveGroup).first { $0.id == jobID }?.invited == slot.start)
        recipient.setVisible(true, group: groupRoom)
        #expect(recipient.groupEvents(from: start, to: end).contains { $0.title == "Secret Permit Review at the desk" })
        rooms.me = "bystander"
        let other = GroupsModel(rooms: rooms)
        await other.load()
        #expect(other.agentBoards[groupRoom]?.jobs[jobID]?.invited == nil)
        rooms.me = "mckay"
        let secondPhone = GroupsModel(rooms: rooms)
        await secondPhone.load()
        #expect(secondPhone.agentJobs(in: liveGroup).first { $0.id == jobID }?.invited == slot.start)
        // Reloading from group history preserves the invited state.
        await owner.load()
        let reloaded = try #require(owner.group(groupRoom))
        #expect(owner.agentJobs(in: reloaded).first { $0.id == jobID }?.invited == slot.start)
    }
}
