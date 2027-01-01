import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

private func meeting(_ id: UUID, _ title: String = "Studio review") -> CalendarPost {
    let start = Date(timeIntervalSince1970: 2_000_000_000)
    return CalendarPost(kind: .event, id: id, title: title, start: start, end: start.addingTimeInterval(3600),
                        allDay: false, place: "North studio", remindMinutes: 15, askAnswers: true)
}

struct CalendarTests {
    let id = UUID()
    let roles = SharedRoomEvent.roles(["sam": 50, "ana": 75, "lee": 10, "priya": 50])

    private func post(_ p: CalendarPost, _ sender: String = "sam") throws -> SharedRoomEvent {
        .post(id: UUID().uuidString, sender: sender, date: .now, body: try p.encoded())
    }

    private func read(_ events: [SharedRoomEvent], encrypted: Bool = true) -> GroupCalendar {
        GroupCalendar.reading(SharedRoomHistory(events: [roles] + events, members: [], isEncrypted: encrypted))
    }

    @Test func parsingAndCaps() throws {
        var p = meeting(id, String(repeating: "a", count: 120))
        p.place = String(repeating: "b", count: 255)
        let ref = ContentRef(module: .reader, kind: .note, id: id, keyRef: .crk(objectID: id), preview: .init(title: "Notes"))
        p.link = String(decoding: try JSONEncoder().encode(ref), as: UTF8.self)
        let body = try p.encoded()
        #expect(CalendarPost.decode(body) == p)
        #expect(CalendarPost.decode(body + String(repeating: " ", count: 40_001)) == nil)
        #expect(CalendarPost.decode(#"{"kind":"rsvp","v":1,"answer":"yes"}"#) == nil)
        func rejected(_ change: (inout CalendarPost) -> Void) throws {
            var copy = p
            change(&copy)
            let raw = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
            #expect(CalendarPost.decode(raw) == nil)
        }
        try rejected { $0.v = 2 }
        try rejected { $0.title = " " }
        try rejected { $0.title?.append("x") }
        try rejected { $0.place?.append("x") }
        try rejected { $0.link?.append(String(repeating: " ", count: 2048)) }
        try rejected { $0.link = "https://example.com" }
        try rejected { $0.end = $0.start }
        try rejected { $0.remindMinutes = -1 }
        try rejected { $0.askAnswers = nil }
    }

    @Test func identityAndSendTimeAuthority() throws {
        let cancel = CalendarPost(kind: .cancel, id: id)
        var events = try [post(meeting(id), "lee"), post(meeting(id), "unknown"), post(meeting(id)),
                          post(meeting(id, "Maker edit")), post(meeting(id, "Forged"), "priya"), post(cancel, "priya")]
        #expect(read(events, encrypted: false).items.isEmpty)
        #expect(read(events).items[id]?.post.title == "Maker edit")
        events += try [post(meeting(id, "Admin edit"), "ana"), .roles(["sam": 10, "priya": 75, "ana": 50]),
                       post(cancel), post(cancel, "ana"), post(meeting(id, "Demoted"), "ana")]
        let item = try #require(read(events).items[id])
        #expect(item.author == "sam")
        #expect(item.post.title == "Admin edit")
        events += try [post(cancel, "priya"), post(meeting(id), "priya")]
        #expect(read(events).items.isEmpty)
        #expect(try read([post(meeting(id)), post(cancel)]).items.isEmpty)
    }

    @Test func latestAnswerAndTallies() throws {
        let going = CalendarPost(kind: .rsvp, event: id, answer: .going)
        let events = try [post(meeting(id)), post(going), post(going, "lee"), post(going, "priya"),
                          post(CalendarPost(kind: .rsvp, event: id, answer: .maybe)),
                          post(CalendarPost(kind: .rsvp, event: id, answer: .no), "ana")]
        let item = try #require(read(events).items[id])
        #expect(item.count(.going) == 1)
        #expect(item.count(.maybe) == 1)
        #expect(item.count(.no) == 1)
        #expect(item.answers["sam"] == .maybe)
    }

    @Test func snapshotFillsOnlyUnknownEvents() throws {
        var events = try [post(meeting(id)), post(CalendarPost(kind: .rsvp, event: id, answer: .going), "ana")]
        for _ in 0..<80 { events.append(try post(meeting(UUID()))) }
        let original = read(events)
        let parts = try original.snapshots()
        #expect(parts.count > 1)
        #expect(parts.allSatisfy { $0.utf8.count <= 24_000 })
        func snapshot(_ sender: String) -> [SharedRoomEvent] {
            parts.map { .post(id: UUID().uuidString, sender: sender, date: .now, body: $0) }
        }
        let restored = snapshot("ana")
        let copy = read(restored).items
        #expect(copy.mapValues(\.post) == original.items.mapValues(\.post))
        #expect(copy.mapValues(\.author) == original.items.mapValues(\.author))
        #expect(copy[id]?.count(.going) == 1)
        // An admin's copy reports answers; it never stands as anyone's own.
        #expect(copy[id]?.answers.isEmpty == true)
        #expect(copy[id]?.reported["ana"] == .going)
        #expect(try read(restored + [post(CalendarPost(kind: .rsvp, event: id, answer: .no), "ana")]).items[id]?.count(.going) == 0)
        #expect(read(snapshot("sam")).items.isEmpty)
        #expect(read(Array(restored.dropLast())).hasUnreadable)
        // An edit read before the copy of an earlier-made event doesn't take the event over.
        let taken = try #require(try read([post(meeting(id, "Taken"), "priya")] + restored).items[id])
        #expect(taken.author == "sam")
        #expect(taken.post.title == "Studio review")
        // A copy never replaces an event first made after it.
        let later = UUID()
        let fresh = try read([post(meeting(later, "New"), "priya")] + restored).items[later]
        #expect(fresh?.author == "priya")
        #expect(try read([post(meeting(id)), post(CalendarPost(kind: .cancel, id: id))] + restored).items[id] == nil)
        #expect(try read(restored + [post(meeting(id, "Later"))]).items[id]?.post.title == "Later")
    }
}

@Test func allDayDatesAreTheSameEverywhere() throws {
    var denver = Calendar(identifier: .gregorian)
    denver.timeZone = try #require(TimeZone(identifier: "America/Denver"))
    var tokyo = Calendar(identifier: .gregorian)
    tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let picked = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 22)))
    let wire = AllDayDate.wire(picked, in: denver)
    for calendar in [denver, tokyo] {
        let shown = AllDayDate.local(wire, in: calendar)
        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: shown)
                == DateComponents(year: 2026, month: 12, day: 19, hour: 0))
    }
}

private actor CalendarScheduler: ReminderScheduler {
    var current: [PlannedReminder] = []
    func requestPermission() async -> Bool { true }
    func replace(with reminders: [PlannedReminder]) async { current = reminders }
}

@MainActor
struct CalendarRoomTests {
    @Test func setupOnceAndBind() async throws {
        let rooms = FakeRooms()
        let room = try await rooms.create(.group, inviting: ["ana": 75, "lee": 10])
        try await rooms.post(GroupPost.group(name: "Studio", template: .empty, showStatus: false).encoded(), to: room)
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let group = try #require(model.group(room))
        await model.setUpCalendar(in: group)
        await model.setUpCalendar(in: group)
        let channel = try #require(model.group(room)?.channels.first)
        #expect(channel.kind == .calendar)
        #expect(rooms.rooms.count == 2)
        #expect(rooms.rooms[channel.room]?.levels == ["ana": 75])
        #expect(model.groupLayers.first?.visible == false)
    }

    @Test func leavingClearsDeviceChoicesAndAlerts() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        try await owner.send(meeting(UUID()), in: group)
        #expect(await owner.invite("sam", as: .member, to: group))
        rooms.me = "sam"
        let scheduler = CalendarScheduler()
        let member = GroupsModel(rooms: rooms, defaults: defaults, scheduler: scheduler)
        await member.load()
        await member.accept(try #require(member.invites.first))
        member.setVisible(true, group: room)
        let reopened = GroupsModel(rooms: rooms, defaults: defaults, scheduler: scheduler)
        await reopened.load()
        #expect(reopened.groupLayers.first?.visible == true)
        #expect(await scheduler.current.count == 1)
        let joined = try #require(reopened.group(room))
        #expect(await reopened.leave(joined))
        #expect(reopened.groupLayers.isEmpty)
        #expect(await scheduler.current.isEmpty)
        #expect(defaults.stringArray(forKey: "groups.visible") == [])
    }

    @Test func editMuteCancelAndClose() async throws {
        let rooms = FakeRooms()
        let scheduler = CalendarScheduler()
        let model = GroupsModel(rooms: rooms, scheduler: scheduler)
        let room = try #require(await model.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(model.group(room))
        let id = UUID()
        var event = meeting(id)
        try await model.send(event, in: group)
        #expect(await scheduler.current.first?.title == "Studio")
        #expect(await scheduler.current.first?.fireDate == event.start?.addingTimeInterval(-900))
        event.title = "New time"
        event.remindMinutes = 30
        try await model.send(event, in: group)
        #expect(await scheduler.current.first?.body == "New time")
        #expect(await scheduler.current.first?.fireDate == event.start?.addingTimeInterval(-1800))
        await model.setReminders(false, group: room)
        #expect(await scheduler.current.isEmpty)
        await model.setReminders(true, group: room)
        #expect(await scheduler.current.count == 1)
        try await model.send(CalendarPost(kind: .cancel, id: id), in: group)
        #expect(await scheduler.current.isEmpty)
        try await model.send(meeting(UUID()), in: group)
        model.setVisible(true, group: room)
        await model.closeCalendar()
        await model.load()
        #expect(model.groupLayers.isEmpty)
        #expect(await scheduler.current.isEmpty)
    }
}

@MainActor
struct CalendarPageTests {
    @Test func listLineDaysAndTabRouting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2030, month: 3, day: 4, hour: 9)))
        let start = try #require(calendar.date(from: DateComponents(year: 2030, month: 3, day: 6, hour: 18)))
        var post = meeting(UUID())
        (post.start, post.end) = (start, start.addingTimeInterval(26 * 3600))
        var item = GroupCalendar.Item(id: UUID(), author: "sam", created: now, post: post)
        item.answers = ["sam": .going, "ana": .going, "lee": .no]
        let soon = item.line(now: now, calendar: calendar)
        #expect(soon.hasPrefix(start.formatted(.dateTime.weekday(.wide))))
        #expect(soon.hasSuffix("· 2 going"))
        #expect(!soon.contains(":00"))
        let far = item.line(now: now.addingTimeInterval(-30 * 86_400), calendar: calendar)
        #expect(far.hasPrefix(start.formatted(.dateTime.month(.abbreviated).day())))
        let month = try #require(calendar.dateInterval(of: .month, for: now))
        #expect(GroupCalendarView.days(of: [item], in: month, calendar: calendar).map { calendar.component(.day, from: $0) }.sorted() == [6, 7])
        #expect(GroupView.opensCalendar("!a", in: "!a"))
        #expect(!GroupView.opensCalendar("!b", in: "!a"))
        #expect(!GroupView.opensCalendar(nil, in: "!a"))
    }

#if DEBUG
    @Test func samplePagesStayInMemory() {
        #expect(DebugGroupsPreview.samplePages.isSuperset(of: ["gcal", "gevent"]))
        for state in ["sample", "empty", "loading", "failed", "offline"] {
            let model = DebugGroupsPreview.calendarModel(state: state)
            #expect(String(describing: type(of: model.rooms)) == "PreviewGroupRooms")
            #expect(model.snapshotStore == nil)
        }
    }
#endif
}

@MainActor
@Suite struct CalendarTwoUserTests {
    /// Changing an event needs the right role in the room as it is now, not as it was last read.
    @Test func onlyAuthorOrManagerChangesAnEvent() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let id = UUID()
        try await owner.send(meeting(id), in: group)
        #expect(await owner.invite("sam", as: .admin, to: group))
        rooms.me = "sam"
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        await admin.accept(try #require(admin.invites.first))
        let joined = try #require(admin.group(room))
        try await admin.send(meeting(id, "Moved"), in: joined)
        #expect(admin.calendars[room]?.items[id]?.post.title == "Moved")
        // Made a member, while this phone still shows an admin.
        rooms.rooms[room]?.levels["sam"] = GroupRole.member.rawValue
        #expect(admin.ownRole(in: joined)?.manages == true)
        await #expect(throws: SharedRoomError.notAllowed) { try await admin.send(meeting(id, "Again"), in: joined) }
        await #expect(throws: SharedRoomError.notAllowed) { try await admin.send(CalendarPost(kind: .cancel, id: id), in: joined) }
        rooms.me = "mckay"
        await owner.load()
        #expect(owner.calendars[room]?.items[id]?.post.title == "Moved")
    }

    /// A reminder for an event that's gone never blocks the next one, and someone outside the group is shown nothing.
    @Test func reminderRoutingPastMissingAndOutsider() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let id = UUID()
        try await owner.send(meeting(id), in: group)
        func target(_ event: UUID, _ name: String) -> NotificationTarget {
            NotificationTarget(module: .calendar, kind: "event", item: "group:\(room):\(event.uuidString)-2000000000", owner: name)
        }
        let router = AlertRouter()
        router.activate(owner: "mckay")
        router.register(owner)
        router.request(target(UUID(), "mckay"))
        #expect(await router.resolveNow() == .notHere)
        router.request(target(id, "mckay"))
        #expect(await router.resolveNow() == .opened)
        #expect(owner.requestedCalendarEvent?.event == id.uuidString)

        rooms.me = "sam"
        let outsider = GroupsModel(rooms: rooms)
        await outsider.load()
        let other = AlertRouter()
        other.activate(owner: "sam")
        other.register(outsider)
        other.request(target(id, "sam"))
        #expect(await other.resolveNow() == .notHere)
        #expect(outsider.requestedCalendarEvent == nil)
        #expect(outsider.groupEvents(from: .distantPast, to: .distantFuture).isEmpty)
    }

    @Test func memberGoingThenRemoved() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        let id = UUID()
        try await owner.send(meeting(id), in: group)
        try await owner.send(meeting(UUID(), "Lunch"), in: group)
        #expect(await owner.invite("sam", as: .member, to: group))
        rooms.me = "sam"
        let scheduler = CalendarScheduler()
        let member = GroupsModel(rooms: rooms, scheduler: scheduler)
        let registry = try ModuleRegistry(handlers: [], groupEvents: member)
        await member.load()
        await member.accept(try #require(member.invites.first))
        let joined = try #require(member.group(room))
        func visible() -> [AgendaItem] { registry.groupEvents?.groupEvents(from: .distantPast, to: .distantFuture) ?? [] }
        #expect(visible().isEmpty)
        try await member.send(CalendarPost(kind: .rsvp, event: id, answer: .going), in: joined)
        #expect(visible().map(\.title) == ["Studio review · Studio"])
        member.setVisible(true, group: room)
        #expect(visible().count == 2)
        #expect(await scheduler.current.count == 2)
        rooms.me = "mckay"
        await owner.load()
        #expect(owner.calendars[room]?.items[id]?.answers["sam"] == .going)
        let sam = try #require(owner.group(room)?.members.first { $0.username == "sam" })
        #expect(await owner.remove(sam, from: group))
        rooms.me = "sam"
        await member.load()
        #expect(visible().isEmpty)
        #expect(await scheduler.current.isEmpty)
    }

    @Test("Two-user live: event, RSVP and removal", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}
