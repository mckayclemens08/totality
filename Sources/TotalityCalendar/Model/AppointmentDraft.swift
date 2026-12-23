import Foundation
import TotalityCore

/// Interprets the chosen message on-device. The form keeps only the extracted fields and chat link.
struct AppointmentDraft {
    var event: EventDraft
    let timeNote: String
    let needsTimeConfirmation: Bool
    /// The message is an event someone shared from Calendar, so its name, time and place were meant to be
    /// added and are filled in.
    let isSharedEvent: Bool

    init(text: String, source: AppointmentSource, base: EventDraft, display: Calendar, now: Date) {
        var draft = base
        draft.appointmentSource = source
        if let shared = Self.sharedEvent(in: text, display: display) {
            draft.title = shared.title
            draft.location = shared.location
            if let timing = shared.timing {
                draft.start = timing.start
                draft.end = timing.end
                draft.isAllDay = timing.zone == nil
                draft.importedTimeZoneID = timing.zone?.identifier
            }
            timeNote = shared.timing == nil
                ? "Choose or confirm the date and time before saving. Times are shown in \(display.timeZone.identifier)."
                : ""
            needsTimeConfirmation = shared.timing == nil
            isSharedEvent = true
            event = draft
            return
        }
        isSharedEvent = false
        draft.title = Self.title(in: text)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let links = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
                .filter { ["https", "http"].contains($0.scheme?.lowercased() ?? "") && $0.user == nil && $0.password == nil }
            if links.count == 1 { draft.notes = links[0].absoluteString }
        }
        var note = "Choose or confirm the date and time before saving. Times are shown in \(display.timeZone.identifier)."
        var confirmed = false
        do {
            if let timing = try Self.timing(in: text, display: display, now: now) {
                draft.start = timing.start
                draft.end = timing.end
                draft.location = timing.location
                draft.importedTimeZoneID = timing.zone.identifier
                let shown = display.timeZone.abbreviation(for: timing.start) ?? display.timeZone.identifier
                let zone = timing.zone.secondsFromGMT(for: timing.start) == display.timeZone.secondsFromGMT(for: timing.start)
                    ? "Time zone: \(timing.zoneLabel)" : "Time zone: \(timing.zoneLabel) · shown in \(shown)"
                note = timing.inferred ? "\(zone) · The end time is a guess, an hour after the start." : zone
                confirmed = true
            }
        } catch ZoneProblem.unrecognized(let name) {
            note = "Time zone “\(name)” isn’t recognized. \(note)"
        } catch {
            // The date and time still need confirmation.
        }
        timeNote = note
        needsTimeConfirmation = !confirmed
        event = draft
    }

    private struct SharedEvent {
        let title: String
        let location: String
        /// Nil when the times are written in a way this can't read back exactly. No zone means all day.
        let timing: (start: Date, end: Date, zone: TimeZone?)?
    }

    /// Reads back the summary `CalendarEntry.messageShare` writes: the name, the full date, the time with its
    /// zone, then the place, each on its own line. A group invitation is written the same way, with who it's
    /// from before the name and maybe a note after it all. Nil for any other message.
    private static func sharedEvent(in text: String, display: Calendar) -> SharedEvent? {
        let all = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        let lines = Array(all.prefix { !$0.hasPrefix("Note: ") })
        guard (3...4).contains(lines.count), !lines[0].trimmingCharacters(in: .whitespaces).isEmpty,
              let date = lines[1].wholeMatch(of: /(\p{L}+), (\p{L}+) (\d{1,2}), (\d{4})/) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = display.timeZone
        guard let month = calendar.monthSymbols.firstIndex(of: String(date.2)),
              let day = Int(date.3), let year = Int(date.4) else { return nil }
        let title = String(lines[0].trimmingPrefix(#/Invitation \(.+?\): /#)), location = lines.count == 4 ? lines[3] : ""
        var parts = DateComponents(year: year, month: month + 1, day: day)
        func weekdayMatches(_ start: Date) -> Bool {
            calendar.weekdaySymbols[calendar.component(.weekday, from: start) - 1] == String(date.1)
        }
        if lines[2] == "All day" {
            guard let start = calendar.date(from: parts), weekdayMatches(start) else { return nil }
            return SharedEvent(title: title, location: location, timing: (start, start, nil))
        }
        guard let line = lines[2].wholeMatch(of: /(.+) \(([^()]+)\)/),
              line.1.contains(/\d{1,2}[:.]\d{2}/) else { return nil }
        let unread = SharedEvent(title: title, location: location, timing: nil)
        guard let time = String(line.1).wholeMatch(
            of: /(\d{1,2}):(\d{2})(?:\s*([AP]M))?(?:\s*[-–]\s*(\d{1,2}):(\d{2})\s*([AP]M))?/
        ), let period = time.3 ?? time.6, let starts = clock(time.1, time.2, period) else { return unread }
        parts.hour = starts.0
        parts.minute = starts.1
        // The reader's own zone when it goes by that name that day, so a repeat keeps its wall time.
        let noon = calendar.date(from: DateComponents(year: year, month: month + 1, day: day, hour: 12)) ?? .distantPast
        let name = String(line.2)
        if display.timeZone.abbreviation(for: noon) != name {
            guard let zone = timeZone(named: name) else { return unread }
            calendar.timeZone = zone
        }
        guard let start = matchingDate(parts, in: calendar), weekdayMatches(start) else { return unread }
        var end = start
        if let endHour = time.4, let endMinute = time.5, let endPeriod = time.6 {
            guard let ends = clock(endHour, endMinute, endPeriod) else { return unread }
            parts.hour = ends.0
            parts.minute = ends.1
            guard let explicit = matchingDate(parts, in: calendar), explicit > start else { return unread }
            end = explicit
        }
        return SharedEvent(title: title, location: location, timing: (start, end, calendar.timeZone))
    }

    private static func title(in text: String) -> String {
        // Avoid copying a message or its first sentence into a title, especially from a private chat.
        guard text.range(of: "check-in", options: .caseInsensitive) != nil,
              let name = text.firstMatch(of: /\bDr\. [\p{Lu}][\p{L}'’-]+\b/) else { return "" }
        return "Check-in with \(name.0)"
    }

    private enum ZoneProblem: Error { case unrecognized(String) }

    private static func timing(in text: String, display: Calendar, now: Date) throws
        -> (start: Date, end: Date, location: String, zone: TimeZone, zoneLabel: String, inferred: Bool)? {
        let pattern = /(?i)\b(?:(Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?:day|sday|nesday|rsday|urday)?,?\s+)?(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+(\d{1,2})(?:,?\s+(\d{4}))?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b(?:\s*[-–]\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b)?/
        let matches = text.matches(of: pattern)
        guard matches.count == 1, let match = matches.first else { return nil }
        let (_, weekday, month, day, year, hour, minute, period, endHour, endMinute, endPeriod) = match.output
        let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard let monthIndex = monthNames.firstIndex(of: month.prefix(3).lowercased()), let day = Int(day),
              let starts = clock(hour, minute, period) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = display.timeZone
        var after = text[match.range.upperBound...]
        let suppliedZone = zoneName(in: &after)
        if let suppliedZone {
            guard let zone = timeZone(named: suppliedZone) else { throw ZoneProblem.unrecognized(suppliedZone) }
            calendar.timeZone = zone
        }
        let remainder = after.trimmingCharacters(in: .whitespacesAndNewlines)
        // A dangling range, offset, or additional time needs a manual choice.
        guard !remainder.hasPrefix("-"), !remainder.hasPrefix("–"), !remainder.hasPrefix("+"),
              text.matches(of: /(?i)\b\d{1,2}(?::\d{2})?\s*(?:am|pm)\b/).count == (endHour == nil ? 1 : 2) else { return nil }
        let intendedYear = year.flatMap { Int($0) } ?? calendar.component(.year, from: now)
        var parts = DateComponents(year: intendedYear, month: monthIndex + 1, day: day, hour: starts.0, minute: starts.1)
        if year == nil, let thisYear = calendar.date(from: parts),
           calendar.startOfDay(for: thisYear) < calendar.startOfDay(for: now) { parts.year = intendedYear + 1 }
        guard let start = matchingDate(parts, in: calendar) else { return nil }
        if let weekday {
            let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            guard names[calendar.component(.weekday, from: start) - 1] == weekday.lowercased() else { return nil }
        }
        var end = start.addingTimeInterval(3_600)
        if let endHour, let endPeriod, let ends = clock(endHour, endMinute, endPeriod) {
            parts.hour = ends.0
            parts.minute = ends.1
            guard let explicit = matchingDate(parts, in: calendar), explicit > start else { return nil }
            end = explicit
        } else if endHour != nil { return nil }
        let place = remainder.firstMatch(of: /(?i)\A(?:at|in)\s+([^.!?\n]+?)(?=\s+https?:\/\/|[.!?\n]|\z)/)
        let zoneLabel = suppliedZone ?? calendar.timeZone.abbreviation(for: start) ?? calendar.timeZone.identifier
        return (start, end, place.map { String($0.1).trimmingCharacters(in: .whitespaces) } ?? "", calendar.timeZone, zoneLabel, endHour == nil)
    }

    private static func zoneName(in tail: inout Substring) -> String? {
        if let match = tail.firstMatch(of: /(?i)\A[ \t]*(?:,[ \t]*)?\(?[ \t]*(?:in[ \t]+)?((?:UTC|GMT)?[+-]\d{1,4}(?::\d{2})?|[a-z_+-]+(?:\/[a-z0-9_+-]+)+|(?:[a-z]+[ \t]+){1,4}time\b)\)?/) {
            tail = tail[match.range.upperBound...]
            return String(match.1)
        }
        guard let match = tail.firstMatch(of: /(?i)\A[ \t]*(?:,[ \t]*)?\(?[ \t]*(?:in[ \t]+)?([a-z]{2,8})\b\)?/) else { return nil }
        let name = String(match.1)
        let rest = tail[match.range.upperBound...]
        let isolated = name.count <= 4 && rest.firstMatch(of: /(?i)\A[ \t]*(?:[.!?,]|at\b|in\b|\z)/) != nil
        guard !["at", "in", "on", "or", "to"].contains(name.lowercased()),
              timeZone(named: name) != nil || name == name.uppercased() || isolated else { return nil }
        tail = tail[match.range.upperBound...]
        return name
    }

    private static func timeZone(named name: String) -> TimeZone? {
        let label = name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let regions = ["et": "America/New_York", "eastern time": "America/New_York",
                       "ct": "America/Chicago", "central time": "America/Chicago",
                       "mt": "America/Denver", "mountain time": "America/Denver",
                       "pt": "America/Los_Angeles", "pacific time": "America/Los_Angeles"]
        if let id = regions[label] { return TimeZone(identifier: id) }
        let offsets = ["utc": 0, "gmt": 0, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7,
                       "cst": -6, "cdt": -5, "est": -5, "edt": -4,
                       "eastern standard time": -5, "eastern daylight time": -4,
                       "central standard time": -6, "central daylight time": -5,
                       "mountain standard time": -7, "mountain daylight time": -6,
                       "pacific standard time": -8, "pacific daylight time": -7]
        if let hours = offsets[label] { return TimeZone(secondsFromGMT: hours * 3_600) }
        guard name.contains("/") else { return nil }
        return TimeZone(identifier: name)
    }

    private static func matchingDate(_ parts: DateComponents, in calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: parts),
              calendar.date(date, matchesComponents: parts) else { return nil }
        // A wall time repeated at the fall DST transition is ambiguous without a fixed offset.
        let previousDay = calendar.startOfDay(for: date).addingTimeInterval(-1)
        let first = calendar.nextDate(after: previousDay, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .first)
        let last = calendar.nextDate(after: previousDay, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .last)
        guard first == last else { return nil }
        return date
    }

    private static func clock(_ hour: Substring, _ minute: Substring?, _ period: Substring) -> (Int, Int)? {
        guard let hour = Int(hour), (1...12).contains(hour), let minute = Int(minute ?? "0"), (0..<60).contains(minute) else { return nil }
        return (hour % 12 + (period.lowercased() == "pm" ? 12 : 0), minute)
    }
}
