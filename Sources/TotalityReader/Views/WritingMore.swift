import SwiftUI
import TotalityUI

/// When a version was kept, said the short way: "Yesterday, 6:40 PM", "Tuesday, 9:02 AM", then the date.
enum VersionDate {
    static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Today, \(time)" }
        if days == 1 { return "Yesterday, \(time)" }
        if days > 1, days < 7 { return "\(date.formatted(style.weekday(.wide))), \(time)" }
        style = style.month(.abbreviated).day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        return "\(date.formatted(style)), \(time)"
    }
}

/// What the writing page shows only once it's wanted.
enum WritingReveal {
    /// Counts stay off the page until they're switched on or there's a goal to show.
    static func counts(enabled: Bool, docTarget: Int?, dailyTarget: Int) -> Bool {
        enabled || docTarget != nil || dailyTarget > 0
    }

    /// Citation and cross-reference buttons join the bar once the doc uses them.
    static func scholarlyTools(text: String, labels: Int) -> Bool {
        labels > 0 || text.contains("[@")
    }

    /// A typed goal as a number of words; nil for none.
    static func goal(_ typed: String) -> Int? {
        Int(typed.filter(\.isNumber)).flatMap { $0 > 0 ? min($0, 1_000_000) : nil }
    }
}

/// Words typed that haven't saved yet, held so that leaving the doc can't lose them.
struct UnsavedNote {
    var title: String
    var text: String
    var base: String?
    var version: Date
    var photos: [NotePhoto]
}

/// Lets a sheet close before one of its buttons acts, since what it opens belongs to the page underneath.
struct AfterSheetButtonStyle: PrimitiveButtonStyle {
    let run: (@escaping () -> Void) -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            run { configuration.trigger() }
        } label: {
            configuration.label
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
