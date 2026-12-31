import Foundation

/// Someone invited by email. Kept inside the event, so it's sealed with the rest of it.
struct EventGuest: Codable, Hashable, Sendable {
    enum Answer: String, Codable, Sendable {
        case yes, maybe, no

        var said: String { "Said \(rawValue)" }
        var partStat: String {
            switch self {
            case .yes: "ACCEPTED"
            case .maybe: "TENTATIVE"
            case .no: "DECLINED"
            }
        }
    }

    /// The most one mail can carry.
    static let maxPerEvent = 10

    var address: String
    var name: String = ""
    var answer: Answer?
    var invited = false

    var status: String {
        answer?.said ?? (invited ? "Invited" : "Gets a normal email invite")
    }

    /// Nothing that could break out of a header or an iCalendar line.
    static func isAddress(_ text: String) -> Bool {
        text.count <= 254 && text.wholeMatch(of: /[^@\s,;:<>"\\]+@[^@\s,;:<>"\\]+\.[^@\s,;:<>"\\]+/) != nil
    }
}

/// Writes the calendar file for an invitation or an answer.
enum InvitationFile {
    static func uid(for event: CalendarEvent) -> String { "\(event.id.uuidString.lowercased())@usetotality.com" }

    struct Content {
        var method: String
        var uid: String
        var sequence: Int
        var title: String
        var location = ""
        var start: Date
        var end: Date
        var isAllDay: Bool
        var zone: TimeZone
        var frequency: RepeatRule.Frequency?
        var spacing = RepeatSpacing()
        var lastDay: CalendarDay?
        var recurrenceID: Date?
        var skipped: Set<Date> = []
        var organizer: String
        var attendees: [(address: String, answer: EventGuest.Answer?)]
    }

    static func text(_ content: Content, stamp: Date) -> String {
        let local = !content.isAllDay && content.zone.identifier != "GMT"
        func formatted(_ date: Date, _ format: String, _ zone: TimeZone) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        func time(_ name: String, _ date: Date) -> String {
            if content.isAllDay { return "\(name);VALUE=DATE:\(formatted(date, "yyyyMMdd", .gmt))" }
            // A repeating event keeps its wall-clock time, so it goes with its zone.
            if local, content.frequency != nil || content.recurrenceID != nil {
                return "\(name);TZID=\(content.zone.identifier):\(formatted(date, "yyyyMMdd'T'HHmmss", content.zone))"
            }
            return "\(name):\(formatted(date, "yyyyMMdd'T'HHmmss'Z'", .gmt))"
        }
        // An all-day end in the file is the day after the last one.
        let end = content.isAllDay ? content.end.addingTimeInterval(86_400) : content.end
        var lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Totality//Calendar//EN", "METHOD:\(content.method)",
        ]
        // A time with a TZID needs that zone's rules in the file, or Outlook reads the wrong hour.
        if !content.isAllDay, local, content.frequency != nil || content.recurrenceID != nil {
            lines += zoneLines(content.zone, from: content.start)
        }
        lines += [
            "BEGIN:VEVENT", "UID:\(oneLine(content.uid))", "SEQUENCE:\(content.sequence)",
            "DTSTAMP:\(formatted(stamp, "yyyyMMdd'T'HHmmss'Z'", .gmt))",
            time("DTSTART", content.start), time("DTEND", end), "SUMMARY:\(escaped(content.title))",
        ]
        if !content.location.isEmpty { lines.append("LOCATION:\(escaped(content.location))") }
        if let id = content.recurrenceID { lines.append(time("RECURRENCE-ID", id)) }
        if let frequency = content.frequency {
            var rule = "RRULE:" + RepeatRule(frequency: frequency, spacing: content.spacing).rrule
            if let last = content.lastDay {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = content.isAllDay ? .gmt : content.zone
                let dayEnd = last.adding(days: 1, in: calendar).start(in: calendar).addingTimeInterval(-1)
                rule += ";UNTIL=" + formatted(dayEnd, content.isAllDay ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'", .gmt)
            }
            lines.append(rule)
            lines += content.skipped.sorted().map { time("EXDATE", $0) }
        }
        lines.append("ORGANIZER:mailto:\(oneLine(content.organizer))")
        lines += content.attendees.map {
            "ATTENDEE;PARTSTAT=\($0.answer?.partStat ?? "NEEDS-ACTION");RSVP=TRUE:mailto:\(oneLine($0.address))"
        }
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(folded).joined(separator: "\r\n") + "\r\n"
    }

    /// One offset change, as the wall clock read just before it.
    private struct Change {
        let wall: Date
        let from: Int
        let to: Int
        let daylight: Bool
        let month: Int
        /// The weekday and which one of the month: `2SU`, or `-1SU` for the last.
        let day: String
        var rule: String { "\(month) \(day) \(Int(wall.timeIntervalSince1970) % 86_400) \(from) \(to)" }
    }

    /// The zone's VTIMEZONE from the year before the event. Daylight time repeats by a yearly rule where
    /// the zone's next ten years keep to one, and otherwise each change is listed.
    static func zoneLines(_ zone: TimeZone, from start: Date) -> [String] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let year = utc.component(.year, from: start) - 1
        let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        func changes(in year: Int) -> [Change] {
            guard var cursor = utc.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = utc.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return [] }
            var found: [Change] = []
            while let next = zone.nextDaylightSavingTimeTransition(after: cursor), next < end, next > cursor, found.count < 6 {
                let from = zone.secondsFromGMT(for: next.addingTimeInterval(-1))
                let after = next.addingTimeInterval(1)
                let wall = next.addingTimeInterval(TimeInterval(from))
                let parts = utc.dateComponents([.month, .day, .weekday], from: wall)
                let day = parts.day ?? 1
                let length = utc.range(of: .day, in: .month, for: wall)?.count ?? 31
                let week = day + 7 > length ? -1 : (day - 1) / 7 + 1
                found.append(Change(
                    wall: wall, from: from, to: zone.secondsFromGMT(for: after), daylight: zone.isDaylightSavingTime(for: after),
                    month: parts.month ?? 1, day: "\(week)\(names[(parts.weekday ?? 1) - 1])"
                ))
                cursor = next
            }
            return found
        }
        func offset(_ seconds: Int) -> String {
            String(format: "%@%02d%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3_600, abs(seconds) / 60 % 60)
        }
        func part(_ kind: String, _ first: String, _ from: Int, _ to: Int, _ rule: String?) -> [String] {
            ["BEGIN:\(kind)", "DTSTART:\(first)", "TZOFFSETFROM:\(offset(from))", "TZOFFSETTO:\(offset(to))"]
                + (rule.map { [$0] } ?? []) + ["END:\(kind)"]
        }
        let wallTime = DateFormatter()
        wallTime.locale = Locale(identifier: "en_US_POSIX")
        wallTime.calendar = utc
        wallTime.timeZone = .gmt
        wallTime.dateFormat = "yyyyMMdd'T'HHmmss"
        let years = (year...(year + 11)).map(changes(in:))
        let first = years[0]
        let yearly = !first.isEmpty && years.allSatisfy { $0.map(\.rule) == first.map(\.rule) }
        var lines = ["BEGIN:VTIMEZONE", "TZID:\(zone.identifier)"]
        if years.allSatisfy(\.isEmpty) {
            let seconds = zone.secondsFromGMT(for: start)
            lines += part("STANDARD", "19700101T000000", seconds, seconds, nil)
        } else {
            for change in yearly ? first : years.flatMap({ $0 }) {
                lines += part(
                    change.daylight ? "DAYLIGHT" : "STANDARD", wallTime.string(from: change.wall), change.from, change.to,
                    yearly ? "RRULE:FREQ=YEARLY;BYMONTH=\(change.month);BYDAY=\(change.day)" : nil
                )
            }
        }
        return lines + ["END:VTIMEZONE"]
    }

    private static func oneLine(_ text: String) -> String {
        text.filter { !$0.isNewline }
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    /// Lines stop at 75 bytes, carried on after a space.
    private static func folded(_ line: String) -> String {
        var output = ""
        var length = 0
        for character in line {
            let size = character.utf8.count
            if length + size > 74 {
                output += "\r\n "
                length = 1
            }
            output.append(character)
            length += size
        }
        return output
    }
}
