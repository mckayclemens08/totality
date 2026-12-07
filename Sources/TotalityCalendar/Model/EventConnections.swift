import Foundation
import TotalityCore

extension CalendarEntry {
    public var isAvailableToAsk: Bool {
        if case .own(let occurrence) = source { return occurrence.event.isAvailableToAsk }
        return true
    }

    var sourceCalendarName: String? {
        switch source {
        case .own: "Totality"
        case .device(let event): event.calendarTitle.isEmpty ? (event.google == nil ? "Device calendar" : "Google Calendar") : event.calendarTitle
        case .linked: nil
        }
    }

    func taskDraft(in display: Calendar) -> TaskDraft? {
        guard let sourceCalendarName, let date = linkedDate(in: display) else { return nil }
        let when = date.formatted(Date.FormatStyle(
            date: .abbreviated, time: isAllDay ? .omitted : .shortened, calendar: display, timeZone: display.timeZone
        ).weekday(.abbreviated))
        return TaskDraft(title: "Follow up on \(title)", source: TaskSource(
            module: .calendar, itemID: id, title: title,
            detail: "\(when)\(isAllDay ? " · All day" : "") (\(sourceCalendarName))", date: date
        ))
    }

    func linkedDate(in display: Calendar) -> Date? {
        isAllDay ? connectionDays(in: display)?.first.start(in: display) : start
    }

    func connectionDays(in display: Calendar) -> (first: CalendarDay, last: CalendarDay)? {
        dayBounds(in: display)
    }

    func emailDraft(in display: Calendar) -> EventEmailDraft? {
        guard sourceCalendarName != nil else { return nil }
        var calendar = display
        let zoneID: String?
        switch source {
        case .own(let occurrence): zoneID = occurrence.event.timeZoneID
        case .device(let event): zoneID = event.google?.event.timeZoneID ?? event.timeZoneID
        case .linked: return nil
        }
        if !isAllDay, let zoneID, let zone = TimeZone(identifier: zoneID) { calendar.timeZone = zone }
        let when: String
        if isAllDay, let (first, last) = connectionDays(in: display) {
            let date = Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: display, timeZone: display.timeZone)
            let start = first.start(in: display).formatted(date)
            when = first == last ? "\(start) · All day" : "\(start) – \(last.start(in: display).formatted(date)) · All day"
        } else {
            when = EventConnectionTime.line(from: start, to: end, in: calendar)
        }
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        return EventEmailDraft(subject: title, body: ([title, when] + (place.isEmpty ? [] : [place])).joined(separator: "\n"))
    }
}

@MainActor extension CalendarModel {
    func linkedHit(for entry: CalendarEntry) -> SearchHit {
        SearchHit(module: .calendar, itemID: entry.id, title: entry.title, date: entry.linkedDate(in: display))
    }

    public func taskSourceAvailability(_ source: TaskSource) -> TaskSourceAvailability {
        guard !connectionsClosed, phase == .ready, source.module == .calendar else { return .unavailable }
        if source.itemID.hasPrefix("own-") {
            return ownConnection(source.itemID).availability
        }
        if let entry = entryForAsk(source.itemID) {
            if case .device(let event) = entry.source, event.google == nil, deviceAccess != .allowed { return .unavailable }
            return .available
        }
        return cachedGoogleConnection(source.itemID).availability
    }

    public func resolveTaskSource(_ source: TaskSource) async -> TaskSourceAvailability {
        guard !connectionsClosed, phase == .ready, source.module == .calendar else { return .unavailable }
        if source.itemID.hasPrefix("own-") {
            return await currentOwnConnection(source.itemID).availability
        }
        if source.itemID.hasPrefix("device-google-") {
            return await currentGoogleConnection(source.itemID).availability
        }
        guard source.itemID.hasPrefix("device-"), let date = source.date else { return .unavailable }
        let entries = await connectionEntries(on: CalendarDay(date, in: display))
        guard !Task.isCancelled, !connectionsClosed else { return .unavailable }
        if entries.contains(where: { $0.id == source.itemID }) { return .available }
        // An absent result can be hidden, moved or outside the provider's cached range.
        return .unavailable
    }
}

enum EventConnectionTime {
    static func line(from start: Date, to end: Date, in calendar: Calendar, includeDate: Bool = true, includeYear: Bool = true) -> String {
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
