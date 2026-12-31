import Foundation

/// The supported part of an iCalendar attachment: one event, its invitation or answer. It is outside data, so
/// its size and repeats are limited and nothing it links to is loaded.
struct CalendarInvite: Sendable {
    let uid: String
    let title: String
    let location: String
    let notes: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let zone: TimeZone
    let frequency: RepeatRule.Frequency?
    let spacing: RepeatSpacing
    let lastDay: CalendarDay?
    let recurrenceID: Date?
    let method: Method
    let organizer: Person?
    let attendees: [Person]
    let sequence: Int
    let isCancelled: Bool
    /// Starts of the repeats the invitation leaves out.
    private(set) var skipped: Set<Date>
    /// Its repeat is one Calendar can't copy, so only the first date is kept.
    let oddRepeat: Bool

    static let maxEvents = 50
    static let maxBytes = 256 * 1_024
    static let maxAttendees = 100
    static let maxSkipped = 200

    enum Method: Sendable { case request, reply, cancel }

    struct Person: Sendable, Equatable {
        let address: String
        let name: String
        let answer: EventGuest.Answer?
    }

    enum Problem: Error {
        case invalid, unsupportedRepeat
    }

    /// Every event in the file, for the person to pick from, and how many couldn't be read.
    static func all(_ data: Data, in display: Calendar) throws -> (invites: [CalendarInvite], unreadable: Int) {
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else { throw Problem.invalid }
        var around: [String] = []
        var blocks: [[String]] = []
        var inside = false
        for line in text.components(separatedBy: .newlines) where !line.isEmpty {
            switch line.uppercased() {
            case "BEGIN:VEVENT" where !inside:
                inside = true
                blocks.append([line])
            case "END:VEVENT" where inside:
                inside = false
                blocks[blocks.count - 1].append(line)
            case "END:VCALENDAR" where !inside:
                break
            default:
                if inside { blocks[blocks.count - 1].append(line) } else { around.append(line) }
            }
        }
        guard blocks.count > 1, !inside else { return ([try reading(data, in: display)], 0) }
        guard blocks.count <= maxEvents else { throw Problem.invalid }
        var invites: [CalendarInvite] = []
        var unreadable = 0
        var failure: Error = Problem.invalid
        for block in blocks {
            try Task.checkCancellation()
            let one = (around + block + ["END:VCALENDAR"]).joined(separator: "\r\n")
            do { invites.append(try reading(Data(one.utf8), in: display)) } catch {
                unreadable += 1
                failure = error
            }
        }
        guard !invites.isEmpty else { throw failure }
        // A date changed on its own replaces that date of its series.
        for index in invites.indices where invites[index].frequency != nil {
            let uid = invites[index].uid
            invites[index].skipped.formUnion(invites.filter { $0.uid == uid }.compactMap(\.recurrenceID))
        }
        let series = Set(invites.filter { $0.frequency != nil }.map(\.uid))
        invites.removeAll { $0.method != .cancel && $0.isCancelled && $0.recurrenceID != nil && series.contains($0.uid) }
        return (invites, unreadable)
    }

    private static func reading(_ data: Data, in display: Calendar) throws -> CalendarInvite {
        do { return try CalendarInvite(data, in: display) }
        catch Problem.unsupportedRepeat { return try CalendarInvite(data, in: display, firstDateOnly: true) }
    }

    init(_ data: Data, in display: Calendar, firstDateOnly: Bool = false) throws {
        try Task.checkCancellation()
        guard data.count <= Self.maxBytes, var text = String(data: data, encoding: .utf8) else { throw Problem.invalid }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1].append(contentsOf: line.dropFirst())
            } else {
                lines.append(line)
            }
        }
        var stack: [String] = []
        var fields: [String: Property] = [:]
        var eventCount = 0
        var method = Method.request
        var people: [Property] = []
        var excluded: [Property] = []
        var hasCalendar = false
        for line in lines {
            guard let property = Property(line) else { continue }
            switch property.name {
            case "BEGIN":
                if stack.isEmpty, property.value.uppercased() == "VCALENDAR" { hasCalendar = true }
                if stack == ["VCALENDAR"], property.value.uppercased() == "VEVENT" { eventCount += 1 }
                stack.append(property.value.uppercased())
            case "END":
                guard stack.popLast() == property.value.uppercased() else { throw Problem.invalid }
            default:
                if stack == ["VCALENDAR"], property.name == "METHOD" {
                    switch property.value.uppercased() {
                    case "CANCEL": method = .cancel
                    case "REPLY": method = .reply
                    default: break
                    }
                }
                if stack == ["VCALENDAR", "VEVENT"] {
                    if fields[property.name] != nil, ["RRULE", "DTSTART", "DTEND", "UID", "RECURRENCE-ID"].contains(property.name) {
                        throw Problem.invalid
                    }
                    if property.name == "ATTENDEE" { people.append(property) }
                    if property.name == "EXDATE" { excluded.append(property) }
                    guard people.count <= Self.maxAttendees, excluded.count <= Self.maxSkipped else { throw Problem.invalid }
                    fields[property.name] = property
                }
            }
        }
        guard hasCalendar, stack.isEmpty, eventCount == 1, let uid = fields["UID"]?.value, !uid.isEmpty,
              let first = fields["DTSTART"], let start = first.date(floating: display.timeZone) else { throw Problem.invalid }
        let original = fields["RECURRENCE-ID"]
        let extraDates = ["RDATE", "EXRULE"].contains { fields[$0] != nil }
        guard firstDateOnly || !extraDates,
              original?.parameters["RANGE"] == nil, original == nil || fields["RRULE"] == nil else {
            throw Problem.unsupportedRepeat
        }
        let zone = first.zone(floating: display.timeZone) ?? display.timeZone
        var wall = Calendar(identifier: .gregorian)
        wall.timeZone = zone
        let end: Date
        if let last = fields["DTEND"] {
            guard last.isAllDay == first.isAllDay, let date = last.date(floating: zone), date >= start,
                  !first.isAllDay || date > start else { throw Problem.invalid }
            end = first.isAllDay ? (wall.date(byAdding: .day, value: -1, to: date) ?? start) : date
        } else if let duration = fields["DURATION"] {
            guard let date = duration.end(after: start, allDay: first.isAllDay, in: wall) else { throw Problem.invalid }
            end = date
        } else {
            end = start
        }
        var odd = firstDateOnly && extraDates
        var repeatRule: RepeatRule?
        do { repeatRule = try fields["RRULE"].map { try $0.recurrence(in: wall, from: start) } }
        catch Problem.unsupportedRepeat where firstDateOnly { odd = true }
        if odd { repeatRule = nil }
        oddRepeat = odd
        var skipped: Set<Date> = []
        for property in odd ? [] : excluded {
            for value in property.value.split(separator: ",") {
                var one = property
                one.value = String(value)
                guard repeatRule != nil, skipped.count < Self.maxSkipped, let date = one.date(floating: zone) else {
                    throw Problem.unsupportedRepeat
                }
                skipped.insert(date)
            }
        }
        self.skipped = skipped
        self.method = method
        organizer = fields["ORGANIZER"].flatMap(\.person)
        attendees = people.compactMap(\.person)
        sequence = max(0, fields["SEQUENCE"].flatMap { Int($0.value) } ?? 0)
        isCancelled = method == .cancel || fields["STATUS"]?.value.uppercased() == "CANCELLED"
        recurrenceID = try original.map {
            guard let date = $0.date(floating: zone) else { throw Problem.invalid }
            return date
        }
        self.uid = uid
        title = String((fields["SUMMARY"]?.text ?? "").prefix(500))
        location = String((fields["LOCATION"]?.text ?? "").prefix(500))
        notes = String([fields["DESCRIPTION"]?.text, fields["URL"]?.text].compactMap { $0 }.joined(separator: "\n").prefix(10_000))
        self.start = start
        self.end = end
        isAllDay = first.isAllDay
        self.zone = zone
        frequency = repeatRule?.frequency
        spacing = repeatRule?.spacing ?? RepeatSpacing()
        lastDay = repeatRule?.until
    }

    func draft(in display: Calendar, alerts: [Int]) -> EventDraft {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let first = isAllDay ? CalendarDay(start, in: utc).start(in: display) : start
        let last = isAllDay ? CalendarDay(end, in: utc).start(in: display) : end
        var draft = EventDraft(start: first, end: last)
        draft.title = title
        draft.location = location
        draft.notes = notes
        draft.isAllDay = isAllDay
        draft.frequency = frequency
        draft.spacing = spacing
        draft.until = lastDay?.start(in: display)
        draft.alerts = alerts
        draft.inviteUID = uid
        draft.inviteRecurrenceID = recurrenceID
        draft.importedTimeZoneID = zone.identifier
        draft.organizer = organizer?.address
        draft.inviteSequence = sequence
        draft.skipped = skipped
        return draft
    }

    var originalStart: Date? { recurrenceID ?? (frequency == nil ? nil : start) }

    /// An invite UID identifies a single event. A series uses that UID for every occurrence.
    func matches(_ entry: CalendarEntry, in display: Calendar) -> Bool {
        guard entry.sourceCalendarName != nil else { return false }
        let candidateUID = Self.uid(of: entry)
        if candidateUID == uid {
            switch entry.source {
            case .own(let occurrence):
                let event = occurrence.event
                let exceptionStart = occurrence.start == event.start ? event.inviteRecurrenceID ?? event.occurrenceOrigin?.start : nil
                let candidate = exceptionStart ?? (event.repeatRule == nil ? nil : occurrence.start)
                return candidate == originalStart
            case .device(let event):
                if let google = event.google, google.repeats {
                    guard let original = google.event.originalStart else { return false }
                    return original == originalStart
                }
                return (event.google?.event.originalStart ?? event.originalStart) == originalStart
            case .linked: return false
            }
        }
        // Older local events and EventKit's provider-specific identifiers can only propose a match.
        if candidateUID != nil, case .own = entry.source { return false }
        if case .device(let event) = entry.source, event.google?.event.inviteUID != nil { return false }
        guard entry.isAllDay == isAllDay else { return false }
        let sameStart: Bool
        let sameEnd: Bool
        if isAllDay {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            let days = entry.connectionDays(in: display)
            sameStart = days?.first == CalendarDay(start, in: utc)
            sameEnd = days?.last == CalendarDay(end, in: utc)
        } else {
            sameStart = entry.start == start
            sameEnd = entry.end == end
        }
        guard sameStart else { return false }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return sameEnd && !name.isEmpty && entry.title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    static func uid(of entry: CalendarEntry) -> String? {
        switch entry.source {
        case .own(let occurrence): occurrence.event.inviteUID
        case .device(let event): event.google?.event.inviteUID ?? event.externalID
        case .linked: nil
        }
    }

    private struct Property {
        let name: String
        var value: String
        var parameters: [String: String] = [:]

        init?(_ line: String) {
            var quoted = false
            guard let split = line.firstIndex(where: { character in
                if character == "\"" { quoted.toggle() }
                return character == ":" && !quoted
            }) else { return nil }
            let keys = line[..<split].split(separator: ";")
            guard let first = keys.first else { return nil }
            name = first.uppercased()
            value = String(line[line.index(after: split)...])
            for key in keys.dropFirst() {
                let pair = key.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { parameters[pair[0].uppercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
        }

        var person: Person? {
            guard value.lowercased().hasPrefix("mailto:") else { return nil }
            let address = value.dropFirst(7).trimmingCharacters(in: .whitespaces).lowercased()
            guard EventGuest.isAddress(address) else { return nil }
            let answer: EventGuest.Answer? = switch parameters["PARTSTAT"]?.uppercased() {
            case "ACCEPTED": .yes
            case "TENTATIVE": .maybe
            case "DECLINED": .no
            default: nil
            }
            return Person(address: address, name: String((parameters["CN"] ?? "").prefix(200)), answer: answer)
        }

        var isAllDay: Bool { parameters["VALUE"]?.uppercased() == "DATE" || value.count == 8 }

        func zone(floating: TimeZone) -> TimeZone? {
            if isAllDay || value.hasSuffix("Z") { return .gmt }
            if let id = parameters["TZID"] { return TimeZone(identifier: id) }
            return floating
        }

        func date(floating: TimeZone) -> Date? {
            guard let zone = zone(floating: floating) else { return nil }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.calendar = Calendar(identifier: .gregorian)
            format.timeZone = zone
            format.dateFormat = isAllDay ? "yyyyMMdd" : (value.hasSuffix("Z") ? "yyyyMMdd'T'HHmmss'Z'" : "yyyyMMdd'T'HHmmss")
            guard let parsed = format.date(from: value), format.string(from: parsed) == value else { return nil }
            return parsed
        }

        var text: String {
            var output = ""
            var escaped = false
            for character in value {
                if escaped {
                    output.append(character == "n" || character == "N" ? "\n" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else {
                    output.append(character)
                }
            }
            return output
        }

        func end(after start: Date, allDay: Bool, in calendar: Calendar) -> Date? {
            guard let groups = value.wholeMatch(of: /\AP(?:(\d+)W|(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?)\z/) else { return nil }
            let weeks = groups.1.flatMap { Int($0) } ?? 0
            let days = groups.2.flatMap { Int($0) } ?? 0
            let hours = groups.3.flatMap { Int($0) } ?? 0
            let minutes = groups.4.flatMap { Int($0) } ?? 0
            let seconds = groups.5.flatMap { Int($0) } ?? 0
            guard [weeks, days, hours, minutes, seconds].allSatisfy({ $0 <= 1_000_000 }) else { return nil }
            let totalDays = weeks * 7 + days
            if allDay {
                guard totalDays > 0, hours == 0, minutes == 0, seconds == 0 else { return nil }
                return calendar.date(byAdding: .day, value: totalDays - 1, to: start)
            }
            guard totalDays > 0 || hours > 0 || minutes > 0 || seconds > 0 else { return nil }
            return calendar.date(byAdding: DateComponents(day: totalDays, hour: hours, minute: minutes, second: seconds), to: start)
        }

        static let maxCount = 500

        func recurrence(in calendar: Calendar, from start: Date) throws -> RepeatRule {
            var parts: [String: String] = [:]
            for item in value.uppercased().split(separator: ";") {
                let pair = item.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2, parts.updateValue(pair[1], forKey: pair[0]) == nil else { throw Problem.unsupportedRepeat }
            }
            guard Set(parts.keys).isSubset(of: ["FREQ", "UNTIL", "COUNT", "INTERVAL", "BYDAY", "WKST"]),
                  let frequency = parts["FREQ"].flatMap({ RepeatRule.Frequency(rawValue: $0.lowercased()) }),
                  let interval = parts["INTERVAL"].map({ Int($0) }) ?? 1, (1...RepeatSpacing.maxInterval).contains(interval) else {
                throw Problem.unsupportedRepeat
            }
            func weekday(_ code: Substring) throws -> Int {
                guard let index = RepeatSpacing.codes.firstIndex(of: String(code)) else { throw Problem.unsupportedRepeat }
                return index + 1
            }
            var spacing = RepeatSpacing(interval: interval)
            if let days = parts["BYDAY"] {
                // Only plain weekdays of a weekly repeat, and the first date has to be one of them.
                guard frequency == .weekly else { throw Problem.unsupportedRepeat }
                spacing.weekdays = try days.split(separator: ",").map(weekday)
                guard spacing.weekdays.contains(calendar.component(.weekday, from: start)) else { throw Problem.unsupportedRepeat }
            }
            if let first = parts["WKST"] { spacing.weekStart = try weekday(Substring(first)) }
            if let total = parts["COUNT"] {
                // Kept as the last date it comes to, which is how Calendar ends a repeat.
                guard parts["UNTIL"] == nil, let count = Int(total), (1...Self.maxCount).contains(count) else { throw Problem.unsupportedRepeat }
                let open = RepeatRule(frequency: frequency, spacing: spacing)
                let event = CalendarEvent(
                    id: UUID(), title: "", location: "", notes: "", start: start, end: start, isAllDay: false,
                    timeZoneID: calendar.timeZone.identifier, repeatRule: open)
                let longest = [RepeatRule.Frequency.daily: 1, .weekly: 7, .monthly: 31, .yearly: 366][frequency] ?? 366
                let first = CalendarDay(start, in: calendar)
                let days = min(count * interval * longest, Self.maxCount * 366)
                let dates = event.occurrences(from: first, through: first.adding(days: days, in: calendar), in: calendar)
                guard dates.count >= count else { throw Problem.unsupportedRepeat }
                return RepeatRule(frequency: frequency, until: CalendarDay(dates[count - 1].start, in: calendar), spacing: spacing)
            }
            guard let until = parts["UNTIL"] else { return RepeatRule(frequency: frequency, spacing: spacing) }
            guard let property = Property("UNTIL:\(until)"),
                  let parsed = property.date(floating: calendar.timeZone) else { throw Problem.invalid }
            var dateCalendar = calendar
            if property.isAllDay { dateCalendar.timeZone = .gmt }
            let day = CalendarDay(parsed, in: dateCalendar)
            let first = CalendarDay(start, in: calendar)
            guard day >= first else { throw Problem.invalid }
            // An UNTIL before the wall time on its final day excludes that day.
            if !property.isAllDay, let wallTime = calendar.date(bySettingHour: calendar.component(.hour, from: start),
                minute: calendar.component(.minute, from: start), second: calendar.component(.second, from: start),
                of: day.start(in: calendar)), wallTime > parsed {
                let previous = day.adding(days: -1, in: calendar)
                guard previous >= first else { throw Problem.invalid }
                return RepeatRule(frequency: frequency, until: previous, spacing: spacing)
            }
            return RepeatRule(frequency: frequency, until: day, spacing: spacing)
        }
    }
}
