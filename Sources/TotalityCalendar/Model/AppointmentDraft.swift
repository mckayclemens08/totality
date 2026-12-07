import Foundation
import TotalityCore

/// Interprets the chosen message on-device. The form keeps only the extracted fields and chat link.
struct AppointmentDraft {
    var event: EventDraft
    let timeNote: String
    let needsTimeConfirmation: Bool

    init(text: String, source: AppointmentSource, base: EventDraft, display: Calendar, now: Date) {
        var draft = base
        draft.appointmentSource = source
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
                note = timing.inferred ? "\(zone) · End time inferred (+1 hr). Adjust before tapping Save." : "\(zone) · Review before tapping Save."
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
