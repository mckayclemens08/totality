#if DEBUG
import Foundation

extension ClockModel {
    /// Seeds the approved mockup's sample Clock (`6:30`, `Alarm tomorrow`, `London 4:41 PM`) in memory only.
    public func applyDebugSample() {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London") ?? calendar.timeZone
        homeSampleDate = london.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 16, minute: 41))
        let cal = calendar
        let startOfToday = cal.startOfDay(for: now)
        let nextDay = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let tomorrow = cal.date(bySettingHour: 6, minute: 30, second: 0, of: nextDay) ?? nextDay
        let alarm = ClockAlarm(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000901")!,
            hour: 6,
            minute: 30,
            label: "Wake up",
            date: tomorrow,
            isOn: true
        )
        device = ClockDevice(alarms: [alarm])
        items = ClockItems(
            cities: [
                WorldCity(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000902")!,
                    name: "London",
                    timeZoneID: "Europe/London",
                    order: 0,
                    updatedAt: tomorrow
                ),
            ]
        )
        phase = .ready
    }
}
#endif
