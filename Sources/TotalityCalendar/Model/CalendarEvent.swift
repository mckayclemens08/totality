import Foundation
import TotalityCore

/// A date with no time or zone. All-day events and the grid are made of these, so a day stays the
/// same day wherever the person is.
public struct CalendarDay: Codable, Sendable, Hashable, Comparable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, in calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    public static func < (a: CalendarDay, b: CalendarDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    public func start(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }

    public func adding(days: Int, in calendar: Calendar) -> CalendarDay {
        CalendarDay(calendar.date(byAdding: .day, value: days, to: start(in: calendar)) ?? start(in: calendar), in: calendar)
    }

    public func adding(months: Int, in calendar: Calendar) -> CalendarDay {
        CalendarDay(calendar.date(byAdding: .month, value: months, to: firstOfMonth.start(in: calendar)) ?? start(in: calendar), in: calendar)
    }

    public var firstOfMonth: CalendarDay {
        CalendarDay(year: year, month: month, day: 1)
    }

    /// Every cell of a month, whole weeks only, with nil for the days outside it.
    public func monthGrid(in calendar: Calendar) -> [CalendarDay?] {
        let first = firstOfMonth
        let weekday = calendar.component(.weekday, from: first.start(in: calendar))
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let length = calendar.range(of: .day, in: .month, for: first.start(in: calendar))?.count ?? 0
        var cells: [CalendarDay?] = Array(repeating: nil, count: leading)
        cells += (1...max(length, 1)).map { CalendarDay(year: year, month: month, day: $0) }
        cells += Array(repeating: nil, count: (7 - cells.count % 7) % 7)
        return cells
    }
}

public struct RepeatRule: Codable, Sendable, Hashable {
    public enum Frequency: String, Codable, Sendable, CaseIterable {
        case daily, weekly, monthly, yearly

        public var name: String {
            switch self {
            case .daily: "Every day"
            case .weekly: "Every week"
            case .monthly: "Every month"
            case .yearly: "Every year"
            }
        }
    }

    public var frequency: Frequency
    /// The last day it can happen on, in the event's own zone.
    public var until: CalendarDay?
    /// Every how many days, weeks, months or years. These three are optional, so older versions still open
    /// the event; they show it at every one of `frequency`.
    public var interval: Int?
    /// For weeks: the days it happens on, 1 for Sunday through 7 for Saturday, in the event's own zone.
    public var weekdays: [Int]?
    /// The day a week starts on for counting every N weeks. Monday when nil, as in invitation files.
    public var weekStart: Int?

    public init(frequency: Frequency, until: CalendarDay? = nil, spacing: RepeatSpacing = RepeatSpacing()) {
        self.frequency = frequency
        self.until = until
        self.spacing = spacing
    }

    public var spacing: RepeatSpacing {
        get { RepeatSpacing(interval: interval ?? 1, weekdays: frequency == .weekly ? weekdays ?? [] : [], weekStart: weekStart ?? RepeatSpacing.monday) }
        set {
            interval = newValue.interval > 1 ? min(newValue.interval, RepeatSpacing.maxInterval) : nil
            let days = frequency == .weekly ? Array(Set(newValue.weekdays.filter { (1...7).contains($0) })).sorted() : []
            weekdays = days.isEmpty ? nil : days
            weekStart = days.isEmpty || newValue.weekStart == RepeatSpacing.monday ? nil : newValue.weekStart
        }
    }

    /// The part of an RFC 5545 `RRULE` before its end.
    var rrule: String {
        let spacing = spacing
        var line = "FREQ=\(frequency.rawValue.uppercased())"
        if spacing.interval > 1 { line += ";INTERVAL=\(spacing.interval)" }
        if !spacing.weekdays.isEmpty {
            line += ";BYDAY=" + spacing.weekdays.map { RepeatSpacing.codes[$0 - 1] }.joined(separator: ",")
            if spacing.weekStart != RepeatSpacing.monday { line += ";WKST=" + RepeatSpacing.codes[spacing.weekStart - 1] }
        }
        return line
    }

    /// In words, such as "Every 6 months" or "Every 2 weeks on Tue, Thu".
    public var words: String {
        let spacing = spacing
        let unit = frequency.unit
        var text = spacing.interval > 1 ? "Every \(spacing.interval) \(unit)s" : "Every \(unit)"
        if !spacing.weekdays.isEmpty {
            let names = Calendar(identifier: .gregorian).shortWeekdaySymbols
            text += " on " + spacing.weekdays.map { names[$0 - 1] }.joined(separator: ", ")
        }
        return text
    }
}

extension RepeatRule.Frequency {
    public var unit: String {
        switch self {
        case .daily: "day"
        case .weekly: "week"
        case .monthly: "month"
        case .yearly: "year"
        }
    }
}

/// How far apart repeats are, beyond every one.
public struct RepeatSpacing: Codable, Sendable, Hashable {
    public static let monday = 2
    public static let maxInterval = 999
    static let codes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    public var interval: Int
    public var weekdays: [Int]
    public var weekStart: Int

    public init(interval: Int = 1, weekdays: [Int] = [], weekStart: Int = RepeatSpacing.monday) {
        self.interval = max(1, interval)
        self.weekdays = weekdays
        self.weekStart = weekStart
    }

    public var isPlain: Bool { interval == 1 && weekdays.isEmpty }

    /// The same rhythm moved along by some days. The week's start moves too, so which weeks are on stays.
    public func rotated(by days: Int) -> RepeatSpacing {
        guard !weekdays.isEmpty else { return self }
        func turn(_ day: Int) -> Int { ((day - 1 + days) % 7 + 7) % 7 + 1 }
        return RepeatSpacing(interval: interval, weekdays: weekdays.map(turn).sorted(), weekStart: turn(weekStart))
    }
}

/// One of the person's own events. All of this is encrypted at rest, including the times.
public struct CalendarEvent: Identifiable, Codable, Sendable, Hashable {
    /// All-day events are midnight GMT on their first and last days, which keeps them as plain dates.
    public static let allDayZone = "GMT"

    public let id: UUID
    public var title: String
    public var location: String
    public var notes: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var timeZoneID: String
    public var repeatRule: RepeatRule?
    /// Starts of occurrences that were deleted or edited on their own.
    public var skipped: Set<Date>
    /// Minutes before the start. Nil means no reminder.
    public var reminderMinutes: Int?
    /// All the alerts when there are several, earliest ring first. Events saved with one reminder, or none,
    /// don't have it. The first is always kept in `reminderMinutes` too, so the website and older copies of
    /// the app still show a sensible alert. Read and write through `alerts`.
    public var alertMinutes: [Int]?
    public var attachments: [ContentRef]
    var inviteUID: String?
    var inviteRecurrenceID: Date?
    var occurrenceOrigin: OccurrenceOrigin?
    var detachedOccurrences: [Date: UUID]?
    var deletedOccurrences: Set<Date>?
    var appointmentSource: AppointmentSource?
    /// The mail or chat message the event was made from. Optional, so older versions ignore it.
    var cameFrom: CalendarFileSource?
    var callRoomID: String?
    /// People invited by email. All three are optional, so events saved by older versions still read,
    /// and older versions read these.
    var guests: [EventGuest]?
    /// Whether anyone else is on it, so a change Ask makes can say they won't be told.
    public var hasGuests: Bool { !(guests ?? []).isEmpty }
    /// Who sent the invitation: the person's own address for guests they invited.
    var organizer: String?
    var inviteSequence: Int?

    public var isAvailableToAsk: Bool { inviteUID == nil && appointmentSource == nil }
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), title: String, location: String = "", notes: String = "", start: Date, end: Date,
        isAllDay: Bool = false, timeZoneID: String, repeatRule: RepeatRule? = nil, skipped: Set<Date> = [],
        reminderMinutes: Int? = nil, alertMinutes: [Int]? = nil, attachments: [ContentRef] = [],
        createdAt: Date = Date(), updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.location = location
        self.notes = notes
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.timeZoneID = timeZoneID
        self.repeatRule = repeatRule
        self.skipped = skipped
        self.reminderMinutes = reminderMinutes
        self.attachments = attachments
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        if let alertMinutes { alerts = alertMinutes }
    }

    /// Minutes before the start for each alert, earliest ring first. For all-day events they count back from
    /// the all-day hour. If the website changed the single reminder, that wins over the longer list.
    public var alerts: [Int] {
        get {
            if let list = alertMinutes, list.first == reminderMinutes { return list }
            return reminderMinutes.map { [$0] } ?? []
        }
        set {
            let list = Array(AlertOffset.sorted(newValue).prefix(AlertOffset.maxPerEvent))
            reminderMinutes = list.first
            alertMinutes = list.count > 1 ? list : nil
        }
    }

    public var displayTitle: String {
        title.isEmpty ? "Untitled event" : title
    }

    /// The calendar repeats are worked out in, so an event keeps its wall-clock time through
    /// daylight-saving changes and when the person travels.
    public var ownCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .gmt
        return calendar
    }

    /// Every occurrence touching these days, in the person's calendar. Skips straight to the range,
    /// so a daily event from years ago costs the same as a new one.
    public func occurrences(from first: CalendarDay, through last: CalendarDay, in display: Calendar) -> [EventOccurrence] {
        let own = ownCalendar
        let frame = isAllDay ? own : display
        let lower = first.start(in: frame)
        let upper = last.adding(days: 1, in: frame).start(in: frame)
        let length = end.timeIntervalSince(start)
        // An all-day end is the start of its last day, so it runs one day past that.
        let span = max(length, 0) + (isAllDay ? 86_400 : 0)

        func occurrence(at begin: Date) -> EventOccurrence? {
            let finish = begin.addingTimeInterval(span)
            let touches = begin < upper && (finish > lower || (span == 0 && begin >= lower))
            guard touches, !skipped.contains(begin) else { return nil }
            return EventOccurrence(event: self, start: begin, end: begin.addingTimeInterval(max(length, 0)))
        }

        guard let rule = repeatRule else {
            return [occurrence(at: start)].compactMap { $0 }
        }

        let spacing = rule.spacing
        let perWeek = max(spacing.weekdays.count, 1)
        let approximate: Double = switch rule.frequency {
        case .daily: 86_400
        case .weekly: 604_800 / Double(perWeek)
        case .monthly: 2_678_400
        case .yearly: 31_622_400
        }
        let elapsed = lower.addingTimeInterval(-span).timeIntervalSince(start) / (approximate * Double(spacing.interval))
        var index = elapsed.isFinite ? Int(max(0, min(elapsed - Double(perWeek + 1), Double(Int32.max)))) : 0
        var found: [EventOccurrence] = []
        var misses = 0
        while misses < 500 {
            defer { index += 1 }
            guard let begin = start(ofRepeat: index, rule: rule, in: own) else {
                misses += 1
                continue
            }
            if begin >= upper { break }
            if let until = rule.until, CalendarDay(begin, in: own) > until { break }
            if let hit = occurrence(at: begin) { found.append(hit) }
        }
        return found
    }

    /// Nil when that repeat doesn't exist, like the 31st of a short month. Those are skipped, not
    /// moved, which is what Apple and Google calendars do.
    private func start(ofRepeat index: Int, rule: RepeatRule, in own: Calendar) -> Date? {
        let spacing = rule.spacing
        switch rule.frequency {
        case .daily: return own.date(byAdding: .day, value: index * spacing.interval, to: start)
        case .weekly:
            guard !spacing.weekdays.isEmpty else { return own.date(byAdding: .day, value: index * 7 * spacing.interval, to: start) }
            // Each week that's on gives its days in order. Those before the first date don't exist.
            func place(_ weekday: Int) -> Int { (weekday - spacing.weekStart + 7) % 7 }
            let places = spacing.weekdays.map(place).sorted()
            let days = index / places.count * 7 * spacing.interval + places[index % places.count] - place(own.component(.weekday, from: start))
            return days < 0 ? nil : own.date(byAdding: .day, value: days, to: start)
        case .monthly, .yearly:
            var parts = own.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
            let wanted = parts.day
            if rule.frequency == .monthly {
                parts.month = (parts.month ?? 1) + index * spacing.interval
            } else {
                parts.year = (parts.year ?? 0) + index * spacing.interval
            }
            guard let date = own.date(from: parts), own.component(.day, from: date) == wanted else { return nil }
            return date
        }
    }
}

struct OccurrenceOrigin: Codable, Sendable, Hashable {
    let eventID: UUID
    let start: Date

    var id: String { "\(eventID.uuidString)-\(start.timeIntervalSince1970)" }
    init(eventID: UUID, start: Date) {
        self.eventID = eventID
        self.start = start
    }

    init?(entryID: String) {
        guard entryID.hasPrefix("own-") else { return nil }
        let value = entryID.dropFirst("own-".count)
        guard let eventID = UUID(uuidString: String(value.prefix(36))),
              value.dropFirst(36).first == "-",
              let seconds = Double(value.dropFirst(37)), seconds.isFinite else { return nil }
        self.init(eventID: eventID, start: Date(timeIntervalSince1970: seconds))
    }
}

public struct EventOccurrence: Identifiable, Sendable, Hashable {
    public let event: CalendarEvent
    public let start: Date
    public let end: Date

    var origin: OccurrenceOrigin {
        (start == event.start ? event.occurrenceOrigin : nil) ?? OccurrenceOrigin(eventID: event.id, start: start)
    }

    public var id: String { origin.id }
}
