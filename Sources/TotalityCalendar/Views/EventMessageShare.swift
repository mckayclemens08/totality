import Foundation
import TotalityCore

extension CalendarEntry {
    func messageShare(date: String, time: String, zone: TimeZone) -> ShareRequest {
        let timing = isAllDay ? time : "\(time) (\(EventMessageText.zone(zone, from: start, to: end)))"
        let summary = [date, timing, EventMessageText.line(location)].filter { !$0.isEmpty }.joined(separator: "\n")
        return ShareRequest(
            module: .calendar, kind: .event, title: EventMessageText.line(title), summary: summary,
            disclosure: "Fixed event summary. Notes, guests and attachments stay in Calendar."
        )
    }
}
