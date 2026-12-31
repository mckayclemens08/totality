import SwiftUI
import TotalityUI

/// A big raised button with words, like Start, Pause or Lap.
struct ClockButton: View {
    let title: String
    var systemImage: String?
    var isProminent = false
    let action: () -> Void

    var body: some View {
        HeaderPill(title, systemImage: systemImage, isProminent: isProminent, expands: true, action: action)
    }
}

/// A setting's name with what it's set to.
struct ClockValueRow: View {
    let label: String
    let value: String

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            Text(label).foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(value).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
        }
        .frame(minHeight: Metric.headerButton)
        .padding(.vertical, Space.s1)
        .contentShape(Rectangle())
    }
}

/// An hour and minute as a date today, for a time picker.
func timeDate(hour: Int, minute: Int, calendar: Calendar) -> Date {
    calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
}

/// "7:30" and "AM" apart, as the mockup sets them.
func timeParts(hour: Int, minute: Int, calendar: Calendar) -> (time: String, suffix: String) {
    let date = timeDate(hour: hour, minute: minute, calendar: calendar)
    let style = Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
    let text = date.formatted(style)
    for marker in [calendar.amSymbol, calendar.pmSymbol] where text.hasSuffix(marker) {
        return (String(text.dropLast(marker.count)).trimmingCharacters(in: .whitespaces), marker)
    }
    return (text, "")
}

/// A city's time now, split like `timeParts`.
func cityTime(_ city: WorldCity, at now: Date, calendar: Calendar) -> (time: String, suffix: String) {
    var there = calendar
    there.timeZone = city.timeZone ?? calendar.timeZone
    return timeParts(hour: there.component(.hour, from: now), minute: there.component(.minute, from: now), calendar: calendar)
}
