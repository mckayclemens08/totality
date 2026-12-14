import Foundation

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

    /// Time left today that no timed event covers, up to the end of the last one. Nil when nothing timed
    /// is left today.
    public var freeToday: TimeInterval? {
        let spans = entries(on: today).filter { !$0.isAllDay }.map { DateInterval(start: $0.start, end: max($0.start, $0.end)) }
        return Self.freeTime(between: spans, from: currentDate)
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

    /// The gaps between `spans` from `now` to the end of the last one. Overlaps count once.
    nonisolated static func freeTime(between spans: [DateInterval], from now: Date) -> TimeInterval? {
        let left = spans.filter { $0.end > now }.sorted { $0.start < $1.start }
        guard !left.isEmpty else { return nil }
        var free: TimeInterval = 0
        var cursor = now
        for span in left {
            if span.start > cursor { free += span.start.timeIntervalSince(cursor) }
            cursor = max(cursor, span.end)
        }
        return free
    }
}
