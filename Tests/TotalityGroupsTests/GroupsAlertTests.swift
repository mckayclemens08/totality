import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@Suite("Stage 1 Groups AlertRouter")
@MainActor
struct GroupsAlertTests {
    @Test("Group calendar event alert selects exact event (alreadyHere / arrivesLater / gone)")
    func groupCalendarEventAlert() async throws {
        let owner = "mckay"
        let rooms = FakeRooms(me: owner)
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        let eventID = UUID()
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let post = CalendarPost(
            kind: .event, id: eventID, title: "Critique",
            start: start, end: start.addingTimeInterval(3600),
            allDay: false, place: "Room 2", askAnswers: true
        )

        let router = AlertRouter()
        router.activate(owner: owner)
        router.register(model)

        // arrivesLater: group exists, calendar event not posted yet
        router.request(NotificationTarget(module: .calendar, kind: "event", item: "group:\(room):\(eventID.uuidString)", owner: owner))
        #expect(await router.resolveNow() == .notHere)
        #expect(model.requestedCalendarEvent == nil)

        try await model.send(post, in: group)
        await router.retry(module: .groups)
        #expect(router.current == nil)
        #expect(model.requestedCalendarEvent?.group == room)
        #expect(model.requestedCalendarEvent?.event == eventID.uuidString)

        // alreadyHere
        model.requestedCalendarEvent = nil
        router.request(NotificationTarget(module: .calendar, kind: "event", item: "group:\(room):\(eventID.uuidString)", owner: owner))
        #expect(await router.resolveNow() == .opened)
        #expect(model.requestedCalendarEvent?.group == room)
        #expect(model.requestedCalendarEvent?.event == eventID.uuidString)

        // gone
        router.request(NotificationTarget(module: .groups, kind: "group", item: "", owner: owner))
        if case .gone = await router.resolveNow() {
            #expect(router.takeGoneNotice() != nil)
        } else {
            Issue.record("Expected empty group target to return .gone")
        }
    }

    @Test("Group invite alert selects exact invite room and opens invites sheet")
    func groupInviteAlert() async throws {
        let ownerRooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: ownerRooms)
        let room = try #require(await owner.create(name: "Kiln", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("sam", as: .member, to: group))

        ownerRooms.me = "sam"
        let sam = GroupsModel(rooms: ownerRooms)
        let router = AlertRouter()
        router.activate(owner: "sam")
        router.register(sam)

        router.request(NotificationTarget(module: .groups, kind: "invite", item: room, owner: "sam"))
        #expect(await router.resolveNow() == .notHere)
        #expect(sam.requestedInviteRoom == nil)

        await sam.load()
        await router.retry(module: .groups)
        #expect(router.current == nil)
        #expect(sam.requestedInviteRoom == room)
        #expect(sam.answeringInvites == true)
    }

    @Test("Group channel alert delegates to channelMessageOpener without cancelling AlertRouter")
    func groupChannelAlertKeepsExactEventAndThread() async throws {
        let owner = "mckay"
        let rooms = FakeRooms(me: owner)
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Crew", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        let channel = try #require(model.channels(of: group).first(where: { $0.kind == .text }))

        var seen: (room: String, event: String?, thread: String?, name: String)?
        var ready = false
        model.channelMessageOpener = { target, _, name in
            seen = (target.item, target.event, target.thread, name)
            return ready ? .opened : .notHere
        }

        let router = AlertRouter()
        router.activate(owner: owner)
        router.register(model)
        router.request(NotificationTarget(
            module: .groups, kind: "part", item: channel.room,
            owner: owner, event: "$evt99", thread: "$root1"
        ))
        #expect(await router.resolveNow() == .notHere)
        #expect(router.current?.state == .arriving)
        #expect(seen?.room == channel.room)
        #expect(seen?.event == "$evt99")
        #expect(seen?.thread == "$root1")
        #expect(model.requestedChannelEvent == nil)

        ready = true
        await router.retry(module: .messages)
        #expect(router.current == nil)
        #expect(model.requestedChannelEvent?.room == channel.room)
        #expect(model.requestedChannelEvent?.event == "$evt99")
    }

    @Test("Group doc alert awaits openDocLink and respects cancellation")
    func groupDocAlertAwaitsLookup() async throws {
        let owner = "mckay"
        let rooms = FakeRooms(me: owner)
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "DocsCrew", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        #expect(await model.topUpDocPool(in: group))
        let updatedGroup = try #require(model.group(room))
        let doc = try #require(await model.createDoc(kind: .reader, in: updatedGroup))

        let router = AlertRouter()
        router.activate(owner: owner)
        model.isRequestCurrent = { req in router.current?.id == req }
        router.register(model)

        router.request(NotificationTarget(module: .groups, kind: "part", item: doc, owner: owner))
        #expect(await router.resolveNow() == .opened)
        #expect(model.linkedDoc?.doc == doc)
    }
}
