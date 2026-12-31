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
            "BEGIN:VEVENT", "UID:\(oneLine(content.uid))", "SEQUENCE:\(content.sequence)",
            "DTSTAMP:\(formatted(stamp, "yyyyMMdd'T'HHmmss'Z'", .gmt))",
            time("DTSTART", content.start), time("DTEND", end), "SUMMARY:\(escaped(content.title))",
        ]
        if !content.location.isEmpty { lines.append("LOCATION:\(escaped(content.location))") }
        if let id = content.recurrenceID { lines.append(time("RECURRENCE-ID", id)) }
        if let frequency = content.frequency {
            var rule = "RRULE:FREQ=\(frequency.rawValue.uppercased())"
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
