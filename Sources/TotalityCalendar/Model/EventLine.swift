import Foundation
import TotalityCore

/// Reads a new event's one line, such as "Lunch with Sam Fri 1pm", on this device. The words it reads as a
/// day or a time leave the name; everything it can't read stays in it.
struct EventLine: Equatable {
    var title = ""
    /// The start of the day the line names, or nil when it names none.
    var day: Date?
    /// Minutes after midnight.
    var start: Int?
    var end: Int?
    var isAllDay = false
    /// What was read is already over.
    var hasPassed = false

    var readSomething: Bool { day != nil || start != nil || isAllDay }

    init(_ text: String, now: Date, calendar: Calendar, locale: Locale) {
        var rest = text
        let today = calendar.startOfDay(for: now)
        let nowMinute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)

        /// The first match, taken out of `rest` when `read` can make something of it.
        func take<Value>(_ pattern: String, _ read: ([String]) -> Value?) -> Value? {
            guard let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])(?:"# + pattern + #")(?![\p{L}\p{N}])"#,
                                                       options: .caseInsensitive) else { return nil }
            for match in regex.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                guard let whole = Range(match.range, in: rest) else { continue }
                let groups = (0..<match.numberOfRanges).map { index in
                    Range(match.range(at: index), in: rest).map { String(rest[$0]) } ?? ""
                }
                guard let value = read(groups) else { continue }
                rest.replaceSubrange(whole, with: " ")
                return value
            }
            return nil
        }
        func words(_ list: [String]) -> String {
            list.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        }

        if take(words(["all day", "all-day", "todo el día", "toute la journée", "ganztägig", "tutto il giorno", "dia todo"]), { _ in true }) != nil {
            isAllDay = true
        }

        // Times. A bare number is never one.
        let period = #"(a\.?m\.?|p\.?m\.?)"#
        let clock = #"(\d{1,2})(?:[:.h](\d{2}))?"#
        func minute(_ hour: String, _ minute: String, _ period: String) -> Int? {
            guard var hour = Int(hour), let minute = Int(minute.isEmpty ? "0" : minute), minute < 60 else { return nil }
            if period.isEmpty {
                guard hour < 24 else { return nil }
            } else {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (period.lowercased().hasPrefix("p") ? 12 : 0)
            }
            return hour * 60 + minute
        }
        let lead = #"(?:(?:at|from|um|à|a las|alle|às)\s+)?"#
        let dash = #"\s*(?:-|–|to|until|bis)\s*"#
        let range: (Int, Int?)? = take(lead + clock + #"\s*"# + period + "?" + dash + clock + #"\s*"# + period) { found in
            guard let ends = minute(found[4], found[5], found[6]) else { return nil }
            var starts = minute(found[1], found[2], found[3].isEmpty ? found[6] : found[3])
            // "11-1pm" starts in the morning.
            if found[3].isEmpty, let same = starts, same >= ends { starts = minute(found[1], found[2], "am") }
            guard let starts, starts < ends else { return nil }
            return (starts, ends)
        } ?? take(lead + #"(\d{1,2})[:h](\d{2})"# + dash + #"(\d{1,2})[:h](\d{2})"#) { found in
            guard let starts = minute(found[1], found[2], ""), let ends = minute(found[3], found[4], ""), starts < ends else { return nil }
            return (starts, ends)
        }
        let single: Int? = range != nil ? nil
            : take(lead + clock + #"\s*"# + period) { minute($0[1], $0[2], $0[3]) }
            ?? take(lead + #"(\d{1,2})(?::(\d{2})|h(\d{2})?)(?:\s*Uhr)?"#) { minute($0[1], $0[2].isEmpty ? $0[3] : $0[2], "") }
            ?? take(lead + #"(\d{1,2})\s*Uhr"#) { minute($0[1], "", "") }
            ?? take(#"(?:(?:at|um|à|al|a|ao)\s+)?(noon|midday|mediodía|midi|mittag|mezzogiorno|meio-dia)"#) { _ in 12 * 60 }
            ?? take(#"(?:at\s+)?midnight"#) { _ in 0 }
        start = range?.0 ?? single
        end = range?.1 ?? nil
        if start != nil { isAllDay = false }

        // Days.
        func later(_ days: Int) -> Date? { calendar.date(byAdding: .day, value: days, to: today) }
        let near = ["today": 0, "tonight": 0, "tomorrow": 1, "hoy": 0, "mañana": 1, "aujourd'hui": 0, "aujourd’hui": 0, "demain": 1,
                    "heute": 0, "morgen": 1, "oggi": 0, "domani": 1, "hoje": 0, "amanhã": 1]
        day = take("(" + words(Array(near.keys)) + ")") { near[$0[1].lowercased()].flatMap(later) }

        var localized = calendar
        localized.locale = locale
        var english = calendar
        english.locale = Locale(identifier: "en_US")
        /// Names to their number, in the person's language and in English. Short ones need three letters.
        func names(_ long: [[String]], _ short: [[String]], extra: [String: Int] = [:]) -> [String: Int] {
            var found = extra
            for list in long { for (index, name) in list.enumerated() { found[name.lowercased()] = index } }
            for list in short {
                for (index, name) in list.enumerated() {
                    let name = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    if name.count >= 3 { found[name] = index }
                }
            }
            return found
        }
        if day == nil {
            let months = names([english.monthSymbols, localized.monthSymbols], [english.shortMonthSymbols, localized.shortMonthSymbols],
                               extra: ["sept": 8])
            let month = "(" + words(Array(months.keys)) + #")\.?"#
            let number = #"(\d{1,2})(?:st|nd|rd|th|\.|er)?"#
            let year = #"(?:,?\s+(\d{4}))?"#
            func date(_ name: String, _ number: String, _ year: String) -> Date? {
                guard let index = months[name.lowercased()], let number = Int(number) else { return nil }
                var parts = DateComponents(year: Int(year) ?? calendar.component(.year, from: now), month: index + 1, day: number)
                guard var date = calendar.date(from: parts), calendar.component(.day, from: date) == number else { return nil }
                // A day already gone means next year's, unless the year was written.
                if year.isEmpty, date < today {
                    parts.year = calendar.component(.year, from: now) + 1
                    guard let next = calendar.date(from: parts) else { return nil }
                    date = next
                }
                return date
            }
            day = take(#"(?:(?:on|el|le|am|il)\s+)?"# + month + #"\s+"# + number + year) { date($0[1], $0[2], $0[3]) }
                ?? take(#"(?:(?:on|el|le|am|il)\s+)?"# + number + #"(?:\s+de)?\s+"# + month + year) { date($0[2], $0[1], $0[3]) }
        }
        if day == nil {
            let weekdays = names([english.weekdaySymbols, localized.weekdaySymbols],
                                 [english.shortWeekdaySymbols, localized.shortWeekdaySymbols],
                                 extra: ["tues": 2, "thur": 4, "thurs": 4])
            day = take(#"(?:(?:on|this|el|am|le)\s+)?(next\s+)?("# + words(Array(weekdays.keys)) + #")\.?"#) { found in
                guard let index = weekdays[found[2].lowercased()] else { return nil }
                var away = (index + 1 - calendar.component(.weekday, from: today) + 7) % 7
                // Today's name means today only while the time is still ahead.
                if away == 0, !found[1].isEmpty || start.map({ $0 <= nowMinute }) == true { away = 7 }
                return later(away)
            }
        }
        if let day {
            hasPassed = day < today || (day == today && start.map { $0 < nowMinute } == true)
        }

        var name = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if readSomething {
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ,;-–"))
            for joiner in [" at", " on", " from", " @"] where name.lowercased().hasSuffix(joiner) { name.removeLast(joiner.count) }
        }
        title = readSomething ? name : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The draft with what the line says. `base` is what the event had before anything was typed; a day or time
    /// the line doesn't name stays as it was.
    func applied(to draft: EventDraft, base: EventDraft, now: Date, calendar: Calendar) -> EventDraft {
        var draft = draft
        var from = day ?? calendar.startOfDay(for: base.start)
        let minute = start ?? calendar.component(.hour, from: base.start) * 60 + calendar.component(.minute, from: base.start)
        func at(_ minute: Int, on day: Date) -> Date {
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) ?? day
        }
        // A time alone that's gone by today means tomorrow.
        if day == nil, start != nil, calendar.isDate(from, inSameDayAs: now), at(minute, on: from) < now {
            from = calendar.date(byAdding: .day, value: 1, to: from) ?? from
        }
        let length = base.end.timeIntervalSince(base.start)
        draft.isAllDay = isAllDay || (base.isAllDay && start == nil)
        draft.start = draft.isAllDay ? calendar.startOfDay(for: from) : at(minute, on: from)
        if draft.isAllDay {
            draft.end = draft.start
        } else if let end {
            draft.end = at(end, on: from)
        } else {
            draft.end = draft.start.addingTimeInterval(length > 0 && !base.isAllDay ? length : 3_600)
        }
        return draft
    }
}

/// A new event that was closed without being saved. It's kept in memory so nothing typed is lost.
struct KeptNewEvent {
    var line: String
    var draft: EventDraft
    var timeByHand: Bool
}

extension EventLine {
    /// The name after "with" in a title such as "Lunch with Sam", when it is written as a name.
    static func companion(in title: String) -> String? {
        let words = title.split(separator: " ").map(String.init)
        guard let with = words.lastIndex(where: { $0.lowercased() == "with" }) else { return nil }
        let name = words.dropFirst(with + 1).prefix(2)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
        let named = name.prefix { $0.first?.isUppercase == true }
        return named.isEmpty ? nil : named.joined(separator: " ")
    }

    /// Whether a contact is who was meant: their whole name, their first name or what they're called.
    static func answers(_ person: KnownPerson, to name: String) -> Bool {
        let first = person.name.split(separator: " ").first.map(String.init)
        return [person.name, person.nickname, first].compactMap { $0 }
            .contains { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }
}
