#if DEBUG
import Foundation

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
    public func applyDebugRoute(_ page: String?) {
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
        rebuild()
        debugRoute = page
        openDebugMode()
    }

    func openDebugMode() {
        switch debugRoute {
        case "cal-day": mode = .day
        case "cal-3": mode = .week
        case "cal-list": mode = .schedule
        default: break
        }
    }
}
#endif
