import Foundation
import TotalityCore

/// Google already has an event with the ID that was sent: an earlier try got through.
struct GoogleEventExists: Error {}

/// "This and later" for a repeating Google event, done the way Google documents it: the old series is ended
/// just before the chosen occurrence, and a new one starts there.
extension GoogleCalendars {
    /// An ID made from what's being done, so trying again finds the first try and never makes a second.
    static func newEventID(_ text: String) -> String {
        UUID(derivedFrom: text).uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    /// Stops ours when the opened occurrence changed or went since it was opened.
    func checkVersion(_ key: GoogleEventKey, api: GoogleCalendarAPI, token: String) async throws {
        let item = try await api.item(calendar: key.calendar, event: key.event.id, accessToken: token)
        guard Self.isCurrent(item, key) else { throw GoogleCalendarProblem.changedOnGoogle }
    }

    private static func isCurrent(_ item: [String: Any], _ key: GoogleEventKey) -> Bool {
        if item["status"] as? String == "cancelled" { return false }
        // An answer that isn't this occurrence says nothing about its version.
        guard item["id"] as? String == key.event.id, let opened = key.event.etag, let now = item["etag"] as? String else { return true }
        return opened == now
    }

    /// How many occurrences after the opened one were changed one by one, so "This and later" can say they'll
    /// go back to the series' details before anything is sent. None when the opened one is the first, since
    /// changing all of a series leaves them alone.
    public func changedLater(_ key: GoogleEventKey) async throws -> Int {
        guard let seriesID = key.event.seriesID else { return 0 }
        let (api, token) = try await writer(key.account, calendar: key.calendar)
        let master = try await api.item(calendar: key.calendar, event: seriesID, accessToken: token)
        let boundary = try await originalStart(key, api: api, token: token)
        guard let start = Self.times(of: master)?.start, boundary > start else { return 0 }
        return try await changed(key, seriesID: seriesID, master: master, from: boundary, api: api, token: token)
            .count { $0.originalStart > boundary }
    }

    private static func times(of item: [String: Any]) -> (start: Date, end: Date, isAllDay: Bool)? {
        guard let first = GoogleCalendarAPI.when(item["start"]), let last = GoogleCalendarAPI.when(item["end"]) else { return nil }
        return GoogleCalendarAPI.times(start: first, end: last)
    }

    private func originalStart(_ key: GoogleEventKey, api: GoogleCalendarAPI, token: String) async throws -> Date {
        if let start = key.event.originalStart { return start }
        // Kept from before this was read. Google still has it.
        let item = try await api.item(calendar: key.calendar, event: key.event.id, accessToken: token)
        guard let start = GoogleCalendarAPI.when(item["originalStartTime"]).flatMap({ GoogleCalendarAPI.times(start: $0, end: $0)?.start })
        else { throw GoogleCalendarProblem.unexpected }
        return start
    }

    /// The occurrences from `boundary` on that no longer match their series.
    private func changed(
        _ key: GoogleEventKey, seriesID: String, master: [String: Any], from boundary: Date, api: GoogleCalendarAPI, token: String
    ) async throws -> [GoogleCalendarAPI.Instance] {
        // Asked from a year earlier, since one may have been moved to before the date it belongs to.
        try await api.instances(
            calendar: key.calendar, event: seriesID, from: boundary.addingTimeInterval(-366 * 86_400),
            to: boundary.addingTimeInterval(3 * 366 * 86_400), accessToken: token, series: master
        ).filter { $0.changed && $0.originalStart >= boundary }
    }

    /// Changes, or with no `body` deletes, this occurrence and the ones after it. False when the opened one is
    /// the first, so the caller treats it as all of them. Safe to call again after it stopped part way.
    func splitSeries(
        _ key: GoogleEventKey, seriesID: String, with body: GoogleEventBody?, reverting: Int = 0,
        api: GoogleCalendarAPI, token: String
    ) async throws -> Bool {
        let master = try await api.item(calendar: key.calendar, event: seriesID, accessToken: token)
        guard let first = GoogleCalendarAPI.when(master["start"]), let last = GoogleCalendarAPI.when(master["end"]),
              let times = GoogleCalendarAPI.times(start: first, end: last), let rules = master["recurrence"] as? [String]
        else { throw GoogleCalendarProblem.unexpected }
        let boundary = try await originalStart(key, api: api, token: token)
        guard boundary > times.start else { return false }
        // Ending the old series can't take away extra dates, so those are left to Google Calendar.
        guard !rules.contains(where: { $0.hasPrefix("RDATE") }) else { throw GoogleCalendarProblem.cantSplit }
        let ended = SeriesRule.ended(rules, before: boundary, allDay: times.isAllDay)
        let newID = Self.newEventID("\(key.calendar)\n\(seriesID)\n\(boundary.timeIntervalSince1970)")
        let zone = first.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        let alreadyEnded = ended == rules
        // Ones changed on their own are kept by Google apart from the rule, so ending it wouldn't take them.
        let stale = try await changed(key, seriesID: seriesID, master: master, from: boundary, api: api, token: token)
        func clearStale() async throws {
            for item in stale {
                guard let id = item.id else { continue }
                try await api.delete(calendar: key.calendar, event: id, etag: nil, accessToken: token)
            }
        }

        if alreadyEnded {
            guard let body else {
                try await clearStale()
                return true
            }
            // An earlier try finished ending the old series. The new one must be there.
            let made = try await api.item(calendar: key.calendar, event: newID, accessToken: token)
            guard made["status"] as? String != "cancelled" else { throw GoogleCalendarProblem.changedOnGoogle }
            var fields = body.json(changedFrom: key.event)
            fields["start"] = nil
            fields["end"] = nil
            if !fields.isEmpty {
                try await api.patch(fields: fields, calendar: key.calendar, event: newID, etag: nil, accessToken: token)
            }
            try await clearStale()
            return true
        }

        let opened = try await api.item(calendar: key.calendar, event: key.event.id, accessToken: token)
        guard Self.isCurrent(opened, key) else {
            // The old series still has this date, so a new one left by an earlier try would be a double.
            if body != nil, opened["status"] as? String != "cancelled" {
                try? await api.delete(calendar: key.calendar, event: newID, etag: nil, accessToken: token)
            }
            throw GoogleCalendarProblem.changedOnGoogle
        }
        let version = (master["etag"] as? String).flatMap(GoogleCalendarAPI.etag)

        if let body {
            // A second series would need the guests added to it, which Totality never does.
            guard (master["attendees"] as? [Any] ?? []).isEmpty, !stale.contains(where: \.hasGuests) else {
                throw GoogleCalendarProblem.cantSplit
            }
            let later = stale.count { $0.originalStart > boundary }
            guard later <= reverting else { throw GoogleCalendarProblem.laterChanged(later) }
            let new = try await newSeries(
                key, master: master, rules: rules, body: body, seriesID: seriesID, boundary: boundary,
                masterStart: times.start, masterAllDay: times.isAllDay, zone: zone, api: api, token: token
            )
            var event = new
            event["id"] = newID
            do {
                try await api.insert(fields: event, calendar: key.calendar, accessToken: token)
            } catch is GoogleEventExists {
                event["id"] = nil
                event["status"] = "confirmed"
                try await api.patch(fields: event, calendar: key.calendar, event: newID, etag: nil, accessToken: token)
            }
        }
        do {
            try await api.patch(fields: ["recurrence": ended], calendar: key.calendar, event: seriesID, etag: version, accessToken: token)
        } catch GoogleCalendarProblem.changedOnGoogle {
            if body != nil { try? await api.delete(calendar: key.calendar, event: newID, etag: nil, accessToken: token) }
            throw GoogleCalendarProblem.changedOnGoogle
        }
        try await clearStale()
        return true
    }

    private func newSeries(
        _ key: GoogleEventKey, master: [String: Any], rules: [String], body: GoogleEventBody, seriesID: String,
        boundary: Date, masterStart: Date, masterAllDay: Bool, zone: TimeZone, api: GoogleCalendarAPI, token: String
    ) async throws -> [String: Any] {
        let frame = masterAllDay ? TimeZone.gmt : zone
        let newZone = body.isAllDay ? TimeZone.gmt : zone
        // Where the occurrence belongs in the series, moved by however much the person moved it.
        let start = SeriesShift(from: key.event.start, in: frame, to: body.start, in: newZone)(boundary)
        let shift = SeriesShift(from: boundary, in: frame, to: start, in: newZone)

        let later = try await api.instances(
            calendar: key.calendar, event: seriesID, from: boundary, to: boundary.addingTimeInterval(3 * 366 * 86_400), accessToken: token
        )
        let excluded = SeriesRule.excluded(rules, zone: frame)
        let gone = Set(later.filter(\.cancelled).map(\.originalStart) + excluded).filter { $0 >= boundary }
        var used = 0
        if SeriesRule.count(rules) != nil {
            let earlier = try await api.instances(calendar: key.calendar, event: seriesID, from: masterStart, to: boundary, accessToken: token)
            used = Set(earlier.map(\.originalStart) + excluded).filter { $0 < boundary }.count
        }
        guard let newRules = SeriesRule.continued(
            rules, used: used, dayShift: shift.days, excluded: gone.map { shift($0) }.sorted(), allDay: body.isAllDay, zone: newZone
        ) else { throw GoogleCalendarProblem.cantSplit }

        var event: [String: Any] = [:]
        for name in ["summary", "description", "location", "colorId", "reminders", "visibility", "transparency",
                     "extendedProperties", "conferenceData", "attachments"] {
            event[name] = master[name]
        }
        var changed = body.json(changedFrom: key.event)
        changed["start"] = nil
        changed["end"] = nil
        event.merge(changed) { _, new in new }
        var moved = body
        moved.start = start
        moved.end = start.addingTimeInterval(body.end.timeIntervalSince(body.start))
        moved.timeZone = zone
        let timed = moved.json()
        event["start"] = timed["start"]
        event["end"] = timed["end"]
        event["recurrence"] = newRules
        return event
    }
}

/// Google's repeat rules, RFC 5545 lines like `RRULE:FREQ=WEEKLY;BYDAY=TU`.
enum SeriesRule {
    private static let weekdays = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    private static func parts(_ line: String) -> [String] {
        line.dropFirst("RRULE:".count).split(separator: ";").map(String.init)
    }

    static func count(_ rules: [String]) -> Int? {
        rules.filter { $0.hasPrefix("RRULE:") }.flatMap(parts)
            .first { $0.hasPrefix("COUNT=") }.flatMap { Int($0.dropFirst("COUNT=".count)) }
    }

    /// The old series, stopping just before `boundary`.
    static func ended(_ rules: [String], before boundary: Date, allDay: Bool) -> [String] {
        let until = allDay ? stamp(boundary.addingTimeInterval(-86_400), allDay: true) : stamp(boundary.addingTimeInterval(-1), allDay: false)
        return rules.map { line in
            guard line.hasPrefix("RRULE:") else { return line }
            let kept = parts(line).filter { !$0.hasPrefix("UNTIL=") && !$0.hasPrefix("COUNT=") }
            return "RRULE:" + (kept + ["UNTIL=" + until]).joined(separator: ";")
        }
    }

    /// The new series' rule, or nil when moving to another day can't be said in it.
    static func continued(_ rules: [String], used: Int, dayShift: Int, excluded: [Date], allDay: Bool, zone: TimeZone) -> [String]? {
        var result: [String] = []
        for line in rules where line.hasPrefix("RRULE:") {
            let all = parts(line)
            let weekly = all.contains("FREQ=WEEKLY")
            var kept: [String] = []
            for part in all {
                if part.hasPrefix("COUNT=") {
                    guard let count = Int(part.dropFirst(6)), count > used else { return nil }
                    kept.append("COUNT=\(count - used)")
                } else if part.hasPrefix("UNTIL=") {
                    let value = String(part.dropFirst(6))
                    guard let end = date(value, zone: .gmt) else { return nil }
                    // It moves by the same days, so the last date isn't lost by moving to a later one.
                    let moved = end.addingTimeInterval(Double(dayShift) * 86_400 + (value.count == 8 && !allDay ? 86_399 : 0))
                    kept.append("UNTIL=" + stamp(moved, allDay: allDay))
                } else if dayShift != 0, part.hasPrefix("BY") {
                    guard weekly, part.hasPrefix("BYDAY=") else { return nil }
                    let days = part.dropFirst(6).split(separator: ",").map { weekdays.firstIndex(of: String($0)) }
                    guard days.allSatisfy({ $0 != nil }) else { return nil }
                    kept.append("BYDAY=" + days.map { weekdays[((($0! + dayShift) % 7) + 7) % 7] }.joined(separator: ","))
                } else {
                    kept.append(part)
                }
            }
            result.append("RRULE:" + kept.joined(separator: ";"))
        }
        if !excluded.isEmpty {
            let values = excluded.map { stamp($0, allDay: allDay) }.joined(separator: ",")
            result.append((allDay ? "EXDATE;VALUE=DATE:" : "EXDATE:") + values)
        }
        return result
    }

    /// Dates the series' own lines leave out.
    static func excluded(_ rules: [String], zone: TimeZone) -> [Date] {
        rules.filter { $0.hasPrefix("EXDATE") }.flatMap { line -> [Date] in
            guard let colon = line.firstIndex(of: ":") else { return [] }
            let named = line[..<colon].split(separator: ";").first { $0.hasPrefix("TZID=") }
                .flatMap { TimeZone(identifier: String($0.dropFirst(5))) }
            return line[line.index(after: colon)...].split(separator: ",").compactMap { value in
                date(String(value), zone: named ?? zone)
            }
        }
    }

    private static func date(_ value: String, zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = value.count == 8 || value.hasSuffix("Z") ? .gmt : zone
        let digits = value.filter(\.isNumber)
        func number(_ from: Int, _ length: Int) -> Int? { Int(digits.dropFirst(from).prefix(length)) }
        guard digits.count == 8 || digits.count == 14 else { return nil }
        return calendar.date(from: DateComponents(
            year: number(0, 4), month: number(4, 2), day: number(6, 2),
            hour: digits.count == 14 ? number(8, 2) : 0, minute: digits.count == 14 ? number(10, 2) : 0,
            second: digits.count == 14 ? number(12, 2) : 0
        ))
    }

    static func stamp(_ date: Date, allDay: Bool) -> String {
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        let p = gmt.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d%02d%02d", p.year!, p.month!, p.day!)
        return allDay ? day : day + String(format: "T%02d%02d%02dZ", p.hour!, p.minute!, p.second!)
    }
}

extension GoogleCalendarAPI {
    struct Instance: Sendable {
        let originalStart: Date
        let cancelled: Bool
        var id: String?
        /// Changed on its own. Only worked out when the series is given.
        var changed = false
        var hasGuests = false
    }

    /// Whether an occurrence says or happens something its series doesn't.
    private static func differs(_ item: [String: Any], from series: [String: Any], originalStart: Date) -> Bool {
        func text(_ source: [String: Any], _ name: String, _ usual: String) -> String { source[name] as? String ?? usual }
        let fields = [("summary", ""), ("description", ""), ("location", ""), ("colorId", ""),
                      ("visibility", "default"), ("transparency", "opaque")]
        if fields.contains(where: { text(item, $0.0, $0.1) != text(series, $0.0, $0.1) }) { return true }
        func reminders(_ source: [String: Any]) -> Data? {
            source["reminders"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        }
        if reminders(item) != nil, reminders(series) != nil, reminders(item) != reminders(series) { return true }
        func times(_ source: [String: Any]) -> (start: Date, end: Date, isAllDay: Bool)? {
            guard let first = when(source["start"]), let last = when(source["end"]) else { return nil }
            return Self.times(start: first, end: last)
        }
        guard let own = times(item), let usual = times(series) else { return false }
        return own.start != originalStart || own.isAllDay != usual.isAllDay
            || own.end.timeIntervalSince(own.start) != usual.end.timeIntervalSince(usual.start)
    }

    static func when(_ value: Any?) -> GoogleWhen? {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(GoogleWhen.self, from: data)
    }

    /// Everything Google has for one event, so a new series can keep what Totality doesn't show.
    nonisolated(nonsending) func item(calendar: String, event: String, accessToken: String) async throws -> [String: Any] {
        let data = try await change("GET", try Self.eventsURL(calendar: calendar, event: event), body: nil, etag: nil, accessToken: accessToken)
        guard let item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw GoogleCalendarProblem.unexpected }
        return item
    }

    /// A repeating event's occurrences between two moments, deleted ones included.
    nonisolated(nonsending) func instances(
        calendar: String, event: String, from: Date, to: Date, accessToken: String, series: [String: Any]? = nil
    ) async throws -> [Instance] {
        var found: [Instance] = []
        var page: String?
        var pages = 0
        repeat {
            var components = URLComponents(url: try Self.eventsURL(calendar: calendar, event: event), resolvingAgainstBaseURL: false)!
            components.percentEncodedPath += "/instances"
            components.queryItems = [
                URLQueryItem(name: "showDeleted", value: "true"), URLQueryItem(name: "maxResults", value: "\(Self.pageSize)"),
                URLQueryItem(name: "timeMin", value: Self.stamp(from)), URLQueryItem(name: "timeMax", value: Self.stamp(to)),
            ] + (page.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let data = try await change("GET", components.url!, body: nil, etag: nil, accessToken: accessToken)
            guard let listing = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = listing["items"] as? [[String: Any]] else { throw GoogleCalendarProblem.unexpected }
            for item in items {
                guard let original = Self.when(item["originalStartTime"] ?? item["start"]),
                      let times = Self.times(start: original, end: original) else { continue }
                let cancelled = item["status"] as? String == "cancelled"
                var instance = Instance(originalStart: times.start, cancelled: cancelled, id: item["id"] as? String)
                if let series, !cancelled, instance.id != nil {
                    instance.changed = Self.differs(item, from: series, originalStart: times.start)
                    instance.hasGuests = !(item["attendees"] as? [Any] ?? []).isEmpty
                }
                found.append(instance)
            }
            page = listing["nextPageToken"] as? String
            pages += 1
        } while page != nil && pages < 10
        // Half a list would bring deleted dates back, so it's not used.
        guard page == nil else { throw GoogleCalendarProblem.unexpected }
        return found
    }

    nonisolated(nonsending) func insert(fields: [String: Any], calendar: String, accessToken: String) async throws {
        var components = URLComponents(url: try Self.eventsURL(calendar: calendar, event: nil), resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "conferenceDataVersion", value: "1"), URLQueryItem(name: "supportsAttachments", value: "true"),
        ]
        _ = try await change("POST", components.url!, body: fields, etag: nil, accessToken: accessToken)
    }

    nonisolated(nonsending) func patch(fields: [String: Any], calendar: String, event: String, etag: String?, accessToken: String) async throws {
        _ = try await change("PATCH", try Self.eventsURL(calendar: calendar, event: event), body: fields, etag: etag, accessToken: accessToken)
    }
}
