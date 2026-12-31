import Foundation

/// How one occurrence moved, in days and time of day, so every other date of the series moves the same way.
/// Adding seconds instead would put dates an hour off across a daylight-saving change.
struct SeriesShift {
    private let old: Calendar
    private let new: Calendar
    let days: Int
    private let time: DateComponents
    private let unmoved: Bool

    init(from: Date, in oldZone: TimeZone, to: Date, in newZone: TimeZone) {
        var old = Calendar(identifier: .gregorian)
        old.timeZone = oldZone
        var new = old
        new.timeZone = newZone
        self.old = old
        self.new = new
        var gmt = old
        gmt.timeZone = .gmt
        days = gmt.dateComponents(
            [.day], from: CalendarDay(from, in: old).start(in: gmt), to: CalendarDay(to, in: new).start(in: gmt)
        ).day ?? 0
        time = new.dateComponents([.hour, .minute, .second], from: to)
        unmoved = from == to && oldZone == newZone
    }

    func callAsFunction(_ date: Date) -> Date {
        if unmoved { return date }
        let day = CalendarDay(date, in: old).adding(days: days, in: old)
        var parts = time
        parts.year = day.year
        parts.month = day.month
        parts.day = day.day
        return new.date(from: parts) ?? date
    }
}
