import Foundation
import TotalityCore

extension CalendarEntry {
    func messageShare(date: String, time: String, zone: TimeZone) -> ShareRequest {
        let timing = isAllDay ? time : "\(time) (\(zone.abbreviation(for: start) ?? zone.identifier))"
        let summary = [date, timing, location].filter { !$0.isEmpty }.joined(separator: "\n")
        return ShareRequest(
            module: .calendar, kind: .event, title: title, summary: summary,
            disclosure: "Fixed event summary. Notes, guests and attachments stay in Calendar."
        )
    }
}
