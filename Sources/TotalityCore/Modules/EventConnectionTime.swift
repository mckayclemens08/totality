import Foundation

public enum EventConnectionTime {
    public static func line(from start: Date, to end: Date, in calendar: Calendar, includeDate: Bool = true, includeYear: Bool = true) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, calendar: calendar, timeZone: calendar.timeZone)
        var date = Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        if includeYear { date = date.year() }
        let zone = calendar.timeZone
        let firstZone = zone.abbreviation(for: start) ?? zone.identifier
        let lastZone = zone.abbreviation(for: end) ?? zone.identifier
        let prefix = includeDate ? "\(start.formatted(date)) · " : ""
        guard end > start else { return "\(prefix)\(start.formatted(time)) \(firstZone)" }
        guard calendar.isDate(start, inSameDayAs: end) else {
            return "\(prefix)\(start.formatted(time)) \(firstZone) – \(end.formatted(date)) · \(end.formatted(time)) \(lastZone)"
        }
        if firstZone != lastZone { return "\(prefix)\(start.formatted(time)) \(firstZone) – \(end.formatted(time)) \(lastZone)" }
        let interval = Date.IntervalFormatStyle(time: .shortened, calendar: calendar, timeZone: zone)
        return "\(prefix)\((start..<end).formatted(interval)) \(firstZone)"
    }
}
