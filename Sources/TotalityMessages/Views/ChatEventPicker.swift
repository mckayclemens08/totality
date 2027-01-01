import Foundation
import SwiftUI
import TotalityUI

extension EnvironmentValues {
    @Entry public var chatEventChoices: @MainActor @Sendable () -> [ChatEventChoice] = { [] }
}

/// A copy of one occurrence. Never export notes, attendees, account IDs or private links.
public struct ChatEventChoice: Identifiable, Sendable {
    public let id: UUID
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool

    public init(id: UUID, title: String, start: Date, end: Date, allDay: Bool) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
    }

    var when: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = allDay ? .none : .short
        if allDay { formatter.timeZone = TimeZone(secondsFromGMT: 0) }
        return formatter.string(from: start)
    }

    @MainActor func attach(to delivery: ComposerDelivery) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from: Date())
        if allDay { formatter.dateFormat = "yyyyMMdd" }
        // Calendar stores the last included day at midnight GMT. iCalendar uses an exclusive end.
        let exclusiveEnd = allDay ? end.addingTimeInterval(86_400) : end
        let suffix = allDay ? ";VALUE=DATE" : ""
        let summary = title.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
        let lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Totality//Messages//EN",
                     "BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(stamp)",
                     "DTSTART\(suffix):\(formatter.string(from: start))",
                     "DTEND\(suffix):\(formatter.string(from: exclusiveEnd))", "SUMMARY:\(summary)",
                     "END:VEVENT", "END:VCALENDAR", ""]
        let data = Data(lines.joined(separator: "\r\n").utf8)
        return delivery.add(name: "Event.ics", data: data, kind: .file("text/calendar")) != nil
    }
}

struct ChatEventPicker: View {
    let events: [ChatEventChoice]
    let choose: (ChatEventChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let matches = events.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            .sorted { $0.start < $1.start }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s3) {
                SearchBox("Search events", text: $query)
                Text("Only the title and time will be attached.").font(Typeface.caption)
                if matches.isEmpty { EmptyCard("No events found", systemImage: "calendar") }
                ForEach(matches) { event in
                    Button { choose(event) } label: {
                        SettingsRow(event.title, value: event.when, hasChevron: false)
                            .padding(.horizontal, Space.s4)
                            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
                    }.buttonStyle(SoftPress())
                }
            }.padding(Space.s4)
        }.sheetHeader("Event", onClose: { dismiss() })
        .fullSheet()
    }
}
