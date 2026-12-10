import Foundation
import TotalityCore

/// Finds open time in the person's own calendar. Totality has no shared availability between people,
/// so for a named person it can only draft a message asking them, which needs its own approval.
enum AIFindTime {
    struct Request: Equatable {
        let minutes: Int
        let day: Date
        let person: String?
    }

    static func request(in question: String, now: Date, calendar: Calendar) -> Request? {
        let lower = question.lowercased()
        let asks = ["find a time", "find time", "find an hour", "when am i free", "when could i", "free time",
                    "find a slot", "open slot"].contains { lower.contains($0) }
            || lower.firstMatch(of: /find (\d{1,3}) ?(min|minutes|mins)/) != nil
            || lower.contains("find half an hour") || lower.contains("find a half hour")
        guard asks else { return nil }
        var minutes = 30
        if let match = lower.firstMatch(of: /(\d{1,3}) ?(?:min|minutes|mins)\b/), let value = Int(match.1) {
            minutes = value
        } else if lower.contains("an hour") || lower.contains("1 hour") || lower.contains("one hour") {
            minutes = 60
        } else if let match = lower.firstMatch(of: /(\d) hours?/), let value = Int(match.1) {
            minutes = value * 60
        }
        minutes = min(max(minutes, 10), 8 * 60)
        let found = AIDateResolver.find(in: question, now: now, calendar: calendar)
        let day = calendar.startOfDay(for: found?.hasDay == true ? found!.date : now)
        let person = AIIntentGuard.person(after: ["with "], in: question)
        return Request(minutes: minutes, day: day, person: person)
    }

    /// Up to `limit` open slots between 9 AM and 6 PM, on the half hour, avoiding every event that day.
    static func openings(for request: Request, events: [AIContextItem], now: Date, calendar: Calendar, limit: Int = 3) -> [DateInterval] {
        guard let dayStart = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: request.day),
              let dayEnd = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: request.day) else { return [] }
        let busy = events.compactMap { event -> DateInterval? in
            guard let start = event.date else { return nil }
            let end = event.metadata["end"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
                ?? start.addingTimeInterval(3600)
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        let length = TimeInterval(request.minutes * 60)
        var slots: [DateInterval] = []
        var cursor = dayStart
        // Today, start from the next half hour.
        if calendar.isDate(now, inSameDayAs: request.day), now > cursor {
            let minute = calendar.component(.minute, from: now)
            cursor = calendar.date(byAdding: .minute, value: minute < 30 ? 30 - minute : 60 - minute, to: now) ?? now
            cursor = calendar.date(bySetting: .second, value: 0, of: cursor) ?? cursor
        }
        while cursor.addingTimeInterval(length) <= dayEnd, slots.count < limit {
            let slot = DateInterval(start: cursor, duration: length)
            if let clash = busy.first(where: { $0.intersects(slot) && $0.end != slot.start && $0.start != slot.end }) {
                cursor = max(clash.end, cursor.addingTimeInterval(1800))
                continue
            }
            slots.append(slot)
            cursor = slot.end.addingTimeInterval(1800)
        }
        return slots
    }

    static func text(_ slot: DateInterval, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = calendar.timeZone
        return "\(slot.start.formatted(style))–\(slot.end.formatted(style))"
    }

    static func dayText(_ day: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle().weekday(.wide).month(.wide).day()
        style.timeZone = calendar.timeZone
        return day.formatted(style)
    }
}
