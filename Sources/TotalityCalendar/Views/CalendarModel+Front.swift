import Foundation
import TotalityCore

/// The figures the canvas's Calendar front shows under the month: tomorrow, the free time left today,
/// and what's coming up after that (glass canvas, 2026-12-02).
extension CalendarModel {
    public var tomorrow: CalendarDay {
        today.adding(days: 1, in: display)
    }

    public var tomorrowEntries: [CalendarEntry] {
        entries(on: tomorrow)
    }

    /// The week of the year the chosen day falls in, as the month card's pill says.
    public var selectedWeek: Int {
        display.component(.weekOfYear, from: selectedDay.start(in: display))
    }

    /// The seven days of the chosen day's week, for the strip over the Day view.
    var stripDays: [CalendarDay] {
        let weekday = display.component(.weekday, from: selectedDay.start(in: display))
        let first = selectedDay.adding(days: -((weekday - display.firstWeekday + 7) % 7), in: display)
        return (0..<7).map { first.adding(days: $0, in: display) }
    }

    /// The hours free time is counted in.
    nonisolated static let wakingHours = (from: 7, to: 22)

    /// Waking time left today that no timed event covers, in the person's time zone. Nil when nothing
    /// timed is left today.
    public var freeToday: TimeInterval? {
        let spans = entries(on: today).filter { !$0.isAllDay }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        let midnight = today.start(in: display)
        guard spans.contains(where: { $0.end > currentDate }),
              let wake = display.date(bySettingHour: Self.wakingHours.from, minute: 0, second: 0, of: midnight),
              let sleep = display.date(bySettingHour: Self.wakingHours.to, minute: 0, second: 0, of: midnight) else { return nil }
        return Self.freeTime(between: spans, from: max(currentDate, wake), until: sleep)
    }

    /// The first thing after tomorrow in the schedule's reach.
    public var comingUp: (day: CalendarDay, entry: CalendarEntry)? {
        let after = tomorrow
        // A multi-day event already under way (final exams Monday to Friday) isn't "coming up" on Tuesday.
        for (day, entries) in schedule where day > after {
            if let first = entries.first(where: { $0.dayBounds(in: display).first > after }) {
                return (day, first)
            }
        }
        return nil
    }

    /// Totality's own events have a switch on the Calendars sheet, like every other calendar.
    static let ownCalendarID = "totality.own"

    public var showsOwnEvents: Bool { !hiddenCalendars.contains(Self.ownCalendarID) }

    public func setShowsOwnEvents(_ shows: Bool) {
        setVisible(shows, calendar: DeviceCalendar(id: Self.ownCalendarID, title: "Totality", account: ""))
    }

    /// The front page's large title: "December", "Friday 25", "Dec 25 to 27", "Coming up".
    public var frontTitle: String {
        switch mode {
        case .month:
            written(month, month.year == today.year ? .dateTime.month(.wide) : .dateTime.month(.wide).year())
        case .day:
            selectedDay.firstOfMonth == today.firstOfMonth
                ? "\(written(selectedDay, .dateTime.weekday(.wide))) \(selectedDay.day)"
                : written(selectedDay, .dateTime.weekday(.abbreviated).month(.abbreviated).day())
        case .week: title
        case .schedule: "Coming up"
        }
    }

    /// Tomorrow's count, from the calendars that are switched on.
    var tomorrowLine: String {
        let entries = tomorrowEntries
        guard !entries.isEmpty else { return "Nothing on" }
        let count = entries.count == 1 ? "1 event" : "\(entries.count) events"
        guard let first = entries.filter({ !$0.isAllDay }).map(\.start).min() else { return "\(count), all day" }
        return "\(count), first at \(written(first, .dateTime.hour().minute()))"
    }

    var freeTodayLine: String {
        guard let free = freeToday else { return "Free the rest of today" }
        let minutes = Int(free / 60), hours = minutes / 60
        if hours == 0 { return "\(minutes) min free today" }
        return minutes % 60 == 0 ? "\(hours) hr free today" : "\(hours) hr \(minutes % 60) min free today"
    }

    /// The line under an event's name: "10:00 AM to 10:45 AM · Holladay".
    func detail(of entry: CalendarEntry) -> String {
        if case .linked(let item) = entry.source, item.module == .tasks { return "Task" }
        var parts: [String] = []
        if entry.isAllDay {
            let count = entry.days(in: display).count
            parts.append(count > 1 ? "\(count) days" : "All day")
        } else {
            let start = written(entry.start, .dateTime.hour().minute())
            parts.append(entry.end > entry.start ? "\(start) to \(written(entry.end, .dateTime.hour().minute()))" : start)
        }
        if !entry.location.isEmpty { parts.append(entry.location) }
        if case .device(let event) = entry.source, !event.calendarTitle.isEmpty { parts.append(event.calendarTitle) }
        return parts.joined(separator: " · ")
    }

    /// A column of the three days is narrow, so only when it starts.
    func shortTime(of entry: CalendarEntry) -> String {
        if case .linked(let item) = entry.source, item.module == .tasks { return "Task" }
        return entry.isAllDay ? "All day" : written(entry.start, .dateTime.hour().minute())
    }

    /// A time dragged out on the timeline, to the quarter hour and never shorter than one.
    public func newDraft(on day: CalendarDay, fromMinute: Int, toMinute: Int) -> EventDraft {
        let low = max(0, min(fromMinute, toMinute)) / 15 * 15
        let high = min(24 * 60, (max(fromMinute, toMinute) + 14) / 15 * 15)
        var draft = newDraft(on: day, hour: min(23, low / 60))
        let midnight = day.start(in: display)
        draft.start = display.date(bySettingHour: low / 60, minute: low % 60, second: 0, of: midnight) ?? draft.start
        draft.end = draft.start.addingTimeInterval(TimeInterval(max(15, high - low) * 60))
        return draft
    }

    /// The gaps between `spans` from `now` to `until`, or to the end of the last one. Overlaps count once.
    nonisolated static func freeTime(between spans: [DateInterval], from now: Date, until: Date? = nil) -> TimeInterval? {
        let left = spans.filter { $0.end > now }.sorted { $0.start < $1.start }
        guard !left.isEmpty || until != nil else { return nil }
        var free: TimeInterval = 0
        var cursor = now
        for span in left {
            let gapEnd = until.map { min($0, span.start) } ?? span.start
            if gapEnd > cursor { free += gapEnd.timeIntervalSince(cursor) }
            cursor = max(cursor, span.end)
        }
        if let until, until > cursor { free += until.timeIntervalSince(cursor) }
        return free
    }
}

extension CalendarModel {
    /// The events that match, upcoming first. Own events and kept Google ones have no age limit.
    public func searchEvents(_ query: String) async -> [SearchHit] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        return CalendarSearch.hits(terms: terms, events: events, deviceEvents: await searchableDeviceEvents(), display: display, now: currentDate)
    }

    /// "30 minutes before", "2 alerts", or "None".
    static func alertsSummary(_ alerts: [Int], allDay: Bool) -> String {
        switch alerts.count {
        case 0: "None"
        case 1: AlertOffset.name(alerts[0], allDay: allDay)
        default: "\(alerts.count) alerts"
        }
    }

    static func alerts(_ alerts: [Int], setting minutes: Int, on: Bool) -> [Int] {
        var chosen = Set(alerts)
        if on { chosen.insert(minutes) } else { chosen.remove(minutes) }
        return AlertOffset.sorted(Array(chosen.sorted().prefix(AlertOffset.maxPerEvent)))
    }
}
