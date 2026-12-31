#if DEBUG
import Foundation
import TotalityCore

extension CalendarModel {
    /// Seeds the approved mockup's sample event (`Dentist` at 10:00, in 41 minutes) in memory only.
    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let now = display.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 19)) ?? Date()
        setHomeSampleDate(now)
        let start = now.addingTimeInterval(41 * 60)
        let event = CalendarEvent(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000201")!,
            title: "Dentist",
            location: "",
            notes: "",
            start: start,
            end: start.addingTimeInterval(60 * 60),
            isAllDay: false,
            timeZoneID: TimeZone.current.identifier
        )
        events = [event]
        refreshFailed = false
        phase = .ready
        rebuild()
    }

    /// The mockup pages by name, for photographs: more of the sample week, and the view or page to open.
    public func applyDebugRoute(_ page: String?, state: String = "sample") {
        guard let page else { return }
        func event(_ number: Int, _ title: String, day: Int, hour: Int, minute: Int = 0, lasting: Int = 60, allDay: Bool = false, location: String = "") -> CalendarEvent {
            let start = display.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? Date()
            return CalendarEvent(
                id: UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", number))")!, title: title, location: location,
                notes: "", start: start, end: allDay ? start : start.addingTimeInterval(TimeInterval(lasting * 60)), isAllDay: allDay,
                timeZoneID: display.timeZone.identifier
            )
        }
        events = [
            event(201, "Dentist", day: 25, hour: 10, lasting: 45, location: "Holladay"),
            event(202, "Dinner with Priya", day: 25, hour: 19),
            event(203, "Dawn hike", day: 26, hour: 6, minute: 30),
            event(204, "Leo\u{2019}s birthday", day: 27, hour: 0, allDay: true),
            event(205, "Brunch", day: 27, hour: 11),
        ]
        events[0].location = "1240 E Vine St, Holladay"
        events[0].repeatRule = RepeatRule(frequency: .monthly, spacing: RepeatSpacing(interval: 6))
        events[0].reminderMinutes = 30
        let mail = UUID(uuidString: "00000000-0000-0000-0000-000000000301")!
        events[0].cameFrom = .mail(ContentRef(module: .mail, kind: .mailMarks, id: mail, keyRef: .crk(objectID: mail), preview: .init(title: "See you at 10")))
        let file = UUID(uuidString: "00000000-0000-0000-0000-000000000302")!
        events[0].attachments = [ContentRef(module: .reader, kind: .file, id: file, keyRef: .crk(objectID: file), preview: .init(title: "insurance.pdf"))]
        sampleFile = file
        sampleTravel = 24 * 60 + 20
        sampleWeather = HourForecast(temperature: 41, conditions: "Clear", systemImage: "cloud.sun")
        debugEntry = connectionSampleEntry
        applyDebugSources()
        if page == "event-new" {
            var draft = newDraft()
            draft.guests = [EventGuest(address: "sam@example.com", name: "Sam")]
            draft.alerts = [30]
            keptNewEvent = KeptNewEvent(line: "Lunch with Sam Fri 1pm", draft: draft, timeByHand: false)
        }
        switch state {
        case "empty":
            events = []
            debugUnplanned = nil
            unplanned = []
            googleAccounts = []
            deviceCalendars = []
        case "failed": refreshFailed = true
        case "loading": phase = .loading
        default: break
        }
        rebuild()
        debugRoute = page
        openDebugMode()
    }

    /// Two tasks with no time yet, a connected Google account and this iPhone's calendars, as the mockup.
    private func applyDebugSources() {
        debugUnplanned = ["Fuel canister", "Call Leo"].map {
            AgendaItem(id: "sample-\($0)", title: $0, start: currentDate, end: currentDate, isAllDay: false, module: .tasks)
        }
        unplanned = debugUnplanned ?? []
        debugShowsGoogle = true
        googleAccounts = [GoogleCalendarAccount(address: "alex@example.com", calendars: ["Home", "Work"].map {
            GoogleCalendarState(
                info: GoogleCalendarInfo(id: $0, title: $0, isSubscribed: false, isPrimary: $0 == "Home", isOwned: true),
                isOn: true, syncToken: nil, events: [:])
        }, syncedAt: currentDate)]
        deviceAccess = .allowed
        deviceCalendars = ["Holidays", "iCloud"].map { DeviceCalendar(id: "sample-\($0)", title: $0, account: "") }
        hiddenCalendars.insert("sample-iCloud")
    }

    var connectionSampleEntry: CalendarEntry? {
        events.first.flatMap { event in
            event.occurrences(from: CalendarDay(event.start, in: display), through: CalendarDay(event.start, in: display), in: display)
                .first.map { CalendarEntry(source: .own($0)) }
        }
    }

    static let sampleInvite = Data([
        "BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:REQUEST", "BEGIN:VEVENT", "UID:sample-avalanche",
        "SUMMARY:Avalanche course", "DTSTART:20270109T150000Z", "DTEND:20270109T230000Z",
        "RRULE:FREQ=WEEKLY;COUNT=3", "EXDATE:20270116T150000Z",
        "ORGANIZER;CN=Utah Snow School:mailto:school@example.com", "END:VEVENT", "END:VCALENDAR", "",
    ].joined(separator: "\r\n").utf8)

    func openDebugMode() {
        switch debugRoute {
        case "cal-day": mode = .day
        case "cal-3": mode = .week
        case "cal-list", "m-event": mode = .schedule
        default: break
        }
    }
}
#endif
