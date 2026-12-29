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
}
#endif
