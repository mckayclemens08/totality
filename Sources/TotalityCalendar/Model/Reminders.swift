import Foundation
import TotalityCore

/// What was planned, and how many alerts didn't fit under the limit.
struct ReminderPlan: Equatable {
    var planned: [PlannedReminder]
    var skipped: Int
}

enum ReminderPlanner {
    static let alertPrivacy = "iOS keeps the event’s title and time outside Totality’s encryption. The alert can appear on your Lock Screen and remain in Notification Center after it rings."

    /// iOS keeps 64 pending notifications per app, shared with Tasks, which takes up to 40. The rest are
    /// picked up as these fire and the Calendar is opened again.
    static let limit = 24
    static let horizonDays = 30
    /// All-day events have no start time, so their alerts count back from this hour (minutes after
    /// midnight) unless the Notifications page says otherwise.
    static let allDayMinute = 9 * 60

    static func plan(
        for events: [CalendarEvent], now: Date, display: Calendar, allDayMinute: Int = allDayMinute,
        device: [DeviceEvent] = [], deviceAlerts: [String: [Int]] = [:]
    ) -> [PlannedReminder] {
        planning(for: events, now: now, display: display, allDayMinute: allDayMinute, device: device, deviceAlerts: deviceAlerts).planned
    }

    static func planning(
        for events: [CalendarEvent], now: Date, display: Calendar, allDayMinute: Int = allDayMinute,
        device: [DeviceEvent] = [], deviceAlerts: [String: [Int]] = [:],
        googleDefaults: CalendarAlertDefaults? = nil, silenced: Set<String> = []
    ) -> ReminderPlan {
        let first = CalendarDay(now, in: display)
        let last = first.adding(days: horizonDays, in: display)
        var planned: [PlannedReminder] = []

        func add(_ keyID: String, openItem: String?, title: String, start: Date, day: CalendarDay?, minutes list: [Int]) {
            for minutes in list.prefix(AlertOffset.maxPerEvent) {
                let moment: Date
                let body: String
                if let day {
                    let begin = day.start(in: display)
                    moment = display.date(byAdding: .minute, value: allDayMinute, to: begin) ?? begin
                    body = "All day"
                } else {
                    moment = start
                    body = moment.formatted(date: .abbreviated, time: .shortened)
                }
                let fire = moment.addingTimeInterval(-Double(minutes) * 60)
                guard fire > now else { continue }
                planned.append(PlannedReminder(
                    id: "calendar.\(keyID).\(Int(start.timeIntervalSince1970)).\(minutes)",
                    fireDate: fire, title: title, body: body, openItem: openItem
                ))
            }
        }

        for event in events where !event.alerts.isEmpty {
            for occurrence in event.occurrences(from: first, through: last, in: display) {
                // Canonical `own-` prefix matches CalendarEntry.id (alerts-check.md cause 5).
                add(event.id.uuidString, openItem: "own-" + occurrence.id, title: event.displayTitle, start: occurrence.start,
                    day: event.isAllDay ? CalendarDay(occurrence.start, in: event.ownCalendar) : nil, minutes: event.alerts)
            }
        }
        // Google's events: alerts kept sealed and synced across Totality devices, never sent to Google.
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        for event in device {
            guard case .google = event.origin else { continue }
            let list = deviceAlerts[event.id] ?? (silenced.contains(event.id) ? [] : googleDefaults?.defaults(allDay: event.isAllDay) ?? [])
            guard !list.isEmpty else { continue }
            add(event.id, openItem: "device-\(event.id)-\(Int(event.start.timeIntervalSince1970))", title: event.title.isEmpty ? "Untitled event" : event.title, start: event.start,
                day: event.isAllDay ? CalendarDay(event.start, in: gmt) : nil, minutes: list)
        }
        let sorted = planned.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }
        return ReminderPlan(planned: Array(sorted.prefix(limit)), skipped: max(0, sorted.count - limit))
    }
}
