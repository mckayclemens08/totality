import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Sharing busy, free or focusing with a group (X12): what leaves the phone, and what others read back.
@MainActor
struct AvailabilityTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func span(_ from: Double, _ to: Double) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval(to * 60))
    }

    @Test func oneWordAndWhenItEndsAndNothingElse() {
        #expect(GroupAvailability.now(now, focusingUntil: nil, busy: [span(-30, 45), span(40, 60)]) == .busy(until: now.addingTimeInterval(3600)))
        #expect(GroupAvailability.now(now, focusingUntil: nil, busy: [span(90, 120)]) == .free(until: now.addingTimeInterval(5400)))
        #expect(GroupAvailability.now(now, focusingUntil: now.addingTimeInterval(1500), busy: [span(-5, 60)]) == .focusing(until: now.addingTimeInterval(1500)))
        // Only the timer is shared and it isn't running: that says nothing about being free.
        #expect(GroupAvailability.now(now, focusingUntil: nil, busy: nil) == .hidden)
    }

    @Test func aStatusPastItsEndIsHiddenRatherThanGuessed() {
        let free = GroupAvailability.free(until: now)
        #expect(free.current(at: now.addingTimeInterval(-1)) == free)
        #expect(free.current(at: now) == .hidden)
        #expect(GroupAvailability.focusing(until: now.addingTimeInterval(1500)).label(at: now) == "Focusing · 25m left")
    }

    @Test func lookingAgainDoesNotPostAgain() {
        let free = GroupAvailability.free(until: now.addingTimeInterval(4 * 3600))
        let later = now.addingTimeInterval(30)
        #expect(!GroupAvailability.free(until: later.addingTimeInterval(4 * 3600)).isNews(after: free, at: later))
        #expect(GroupAvailability.free(until: later.addingTimeInterval(1800)).isNews(after: free, at: later), "something was added to the calendar")
        #expect(GroupAvailability.busy(until: later.addingTimeInterval(1800)).isNews(after: free, at: later))
        #expect(!GroupAvailability.hidden.isNews(after: nil, at: now))
        let afternoon = now.addingTimeInterval(3 * 3600)
        #expect(GroupAvailability.free(until: afternoon.addingTimeInterval(4 * 3600)).isNews(after: free, at: afternoon))
    }

    @Test func postsAreCheckedAndNeverAlertAnyone() throws {
        let body = try AgentPost(kind: .availability, end: now, text: "busy").encoded()
        #expect(AgentPost.decode(body)?.text == "busy")
        #expect(SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: body))
        #expect(!SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: #"{"kind":"fbRequest"}"#))
        #expect(!SharedRoomMarker.isBackground(type: "m.text", body: body))
        // Nothing a group posts to keep its own lists in step is a message to anyone.
        for post in try [GroupPost.group(name: "Studio North", template: .empty, showStatus: false).encoded(),
                         GroupPost.binding(to: "!g:totality", kind: .text).encoded(),
                         GroupPost.doc("!d:totality", docKind: .reader, restricted: false, order: 0, docID: UUID()).encoded(),
                         GroupPost(kind: .snapshot, name: "Studio North", template: .empty, entries: []).encoded()] {
            #expect(SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: post))
        }
        #expect(SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: #"{"kind":"contentSnapshot"}"#))
        #expect(!SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: #"{"kind":"topic"}"#))
        // Only a chat or a group's channel can alert.
        for marker in SharedRoomMarker.all {
            #expect(SharedRoomMarker.hasNoMessages(name: marker.name, topic: nil) == (marker != SharedRoomMarker.groupChannel))
        }
        #expect(!SharedRoomMarker.hasNoMessages(name: "Climbing", topic: nil))
        #expect(!AgentPost(kind: .availability, end: now, text: "at the dentist").isValid)
        #expect(!AgentPost(kind: .availability, text: "busy").isValid)
        #expect(!AgentPost(kind: .availability, title: "Dentist", end: now, text: "busy").isValid)
        #expect(!AgentPost(kind: .availability, end: now, text: "hidden").isValid)
    }

    @Test func startsOffAndOthersReadOnlyTheStatus() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Wasatch Trail Crew", template: .club, showStatus: false))
        let group = try #require(owner.group(room))
        var calendarReads = 0
        let busyUntil = Date().addingTimeInterval(1800)
        owner.busyTimes = { start, _ in
            calendarReads += 1
            return [DateInterval(start: start.addingTimeInterval(-60), end: busyUntil)]
        }
        #expect(owner.sharing(in: group) == nil)
        await owner.load()
        #expect(calendarReads == 0, "nothing is read until it's turned on")
        #expect(owner.availability(in: group).allSatisfy { $0.status == .hidden })

        #expect(await owner.setSharing(AvailabilitySharing(), in: group))
        #expect(owner.availability(in: group).first?.status == .busy(until: busyUntil))
        let calendar = try #require(owner.channels(of: group).first { $0.kind == .calendar })
        func posts() -> [AgentPost] {
            (rooms.rooms[calendar.room]?.timeline ?? []).compactMap { event in
                if case .post(_, _, _, let body) = event { return AgentPost.decode(body) }
                return nil
            }.filter { $0.kind == .availability }
        }
        #expect(posts().count == 1)
        await owner.load()
        #expect(posts().count == 1, "nothing changed, so nothing is sent")

        // A calendar that can't be read never turns into "free".
        owner.busyTimes = { _, _ in nil }
        await owner.load()
        #expect(owner.availabilityFailed == [room])
        #expect(posts().count == 1)

        #expect(await owner.setSharing(nil, in: group))
        #expect(owner.availability(in: group).first?.status == .hidden)
        #expect(posts().last?.text == "hidden")
        #expect(owner.availabilityFailed.isEmpty)
    }
}

@MainActor
@Suite("Taking free/busy back")
struct AvailabilityTakeBackTests {
    private func posted(_ rooms: FakeRooms, _ room: String) -> [String] {
        (rooms.rooms[room]?.timeline ?? []).compactMap { event in
            guard case .post(_, _, _, let body) = event, let post = AgentPost.decode(body),
                  post.kind == .availability else { return nil }
            return post.text
        }
    }

    @Test func stoppingWorksAtOnceAndHiddenIsSentLaterWhenTheNetworkFailed() async throws {
        let rooms = FakeRooms()
        let defaults = try #require(UserDefaults(suiteName: "take-back-\(UUID().uuidString)"))
        let owner = GroupsModel(rooms: rooms, defaults: defaults)
        let room = try #require(await owner.create(name: "Wasatch Trail Crew", template: .club, showStatus: false))
        let group = try #require(owner.group(room))
        var reads = 0
        owner.busyTimes = { start, _ in
            reads += 1
            return [DateInterval(start: start, duration: 1800)]
        }
        #expect(await owner.setSharing(AvailabilitySharing(), in: group))
        let calendar = try #require(owner.channels(of: group).first { $0.kind == .calendar }).room

        rooms.failPostTo = [calendar]
        #expect(await owner.setSharing(nil, in: group) == false)
        #expect(owner.sharing(in: group) == nil)
        #expect(owner.availabilityFailed == [room])
        let before = reads
        await owner.load()
        #expect(reads == before, "nothing is read once it's been taken back")
        #expect(posted(rooms, calendar) == ["busy"])

        // The app is closed and opened again, and the network is back.
        await owner.closeCalendar()
        rooms.failPostTo = []
        let again = GroupsModel(rooms: rooms, defaults: defaults)
        again.busyTimes = owner.busyTimes
        #expect(again.availabilityOwed == [room], "kept across the restart")
        await again.load()
        #expect(again.group(room) != nil)
        #expect(again.agentBoards[room] != nil, "\(String(describing: again.notice)) \(again.calendarFailures)")
        #expect(again.availabilityFailed.isEmpty)
        #expect(again.availabilityOwed.isEmpty)
        #expect(posted(rooms, calendar) == ["busy", "hidden"])
        await again.load()
        #expect(posted(rooms, calendar) == ["busy", "hidden"])
        #expect(again.availabilityFailed.isEmpty)
    }

    @Test func leavingAGroupEndsTheStandingGrantAndSharing() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Wasatch Trail Crew", template: .club, showStatus: false))
        let group = try #require(owner.group(room))
        owner.busyTimes = { _, _ in [] }
        await owner.setStandingShare(true, in: group)
        #expect(await owner.setSharing(AvailabilitySharing(), in: group))
        #expect(owner.grant(for: group) != nil)

        try await rooms.leave(room)
        owner.endSharingWhereLeft()

        #expect(owner.agentGrants.isEmpty)
        #expect(owner.availabilitySharing.isEmpty)
    }
}
