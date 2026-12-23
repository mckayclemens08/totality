import SwiftUI
import TotalityUI

/// The four parts' switch, as the mockup draws it: one raised bar, the chosen part filled with the accent.
struct ClockTabs: View {
    @Binding var selection: ClockModel.Tab

    var body: some View {
        // Each as wide as its word, so none is set smaller than the rest. Larger text scrolls instead.
        ViewThatFits(in: .horizontal) {
            tabs
            ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden)
        }
        .padding(Space.s1 + Space.s1 / 4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private var tabs: some View {
        let theme = Theme.current
        return HStack(spacing: 0) {
            ForEach(ClockModel.Tab.allCases, id: \.self) { tab in
                let isOn = tab == selection
                Button {
                    withMotion(Motion.snappy) { selection = tab }
                } label: {
                    Text(tab.title)
                        .font(Typeface.callout.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(isOn ? theme.accentOn.color : theme.textSecondary.color)
                        .padding(.horizontal, Space.s3)
                        .frame(minHeight: Metric.headerButton)
                        .background {
                            if isOn { RoundedRectangle(cornerRadius: Radius.sm + Space.s1, style: .continuous).fill(theme.accent.color) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityAddTraits(isOn ? .isSelected : [])
                if tab != ClockModel.Tab.allCases.last { Spacer(minLength: Space.s1) }
            }
        }
    }
}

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

/// A quiet line with a small icon, like the mockup's notes under the alarms.
struct ClockNote: View {
    let systemImage: String
    let text: String

    var body: some View {
        let theme = Theme.current
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Typeface.caption)
        .foregroundStyle(theme.textSecondary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An empty part's words and its one button.
struct ClockEmpty: View {
    let title: String
    var detail: String? = nil
    let button: String?
    var action: () -> Void = {}

    var body: some View {
        EmptyCard(title, systemImage: "clock", detail: detail) {
            if let button {
                HeaderPill(button, systemImage: "plus", isProminent: true, action: action)
            }
        }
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


/// Reveals a requested row within the existing list without changing its controls.
struct ClockRowScroll<Content: View>: View {
    let request: ClockModel.RowRequest?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { content() }
                .onChange(of: request, initial: true) { _, item in
                    if let item { scroll.scrollTo(item.row, anchor: .center) }
                }
        }
    }
}
