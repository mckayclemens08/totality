import SwiftUI
import TotalityUI

struct MonthView: View {
    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void

    var body: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: Space.s4) {
            ScrollView { grid }
            ScrollView { selectedDay }
                .frame(width: Space.s8 * 5)
        }
        .padding(.horizontal, Space.s4)
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                grid
                selectedDay
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s4)
        }
        #endif
    }

    /// Plain rows of seven: a lazy grid in a scroll view misjudged the last week's height, and the
    /// day's list below rode up over it (2026-12-02). A month is never more than 42 cells.
    private var grid: some View {
        let theme = Theme.current
        let days = model.month.monthGrid(in: model.display)
        let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
        return VStack(spacing: Space.s1) {
            HStack(spacing: 0) {
                ForEach(Array(model.weekdayLetters.enumerated()), id: \.offset) { _, name in
                    Text(name)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { index in
                        if index < week.count, let day = week[index] {
                            DayCell(day: day, model: model)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        // The month sits in a glass card, as on the canvas.
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private var selectedDay: some View {
        let theme = Theme.current
        let entries = model.entries(on: model.selectedDay)
        let next = model.nextEntry?.id
        // The chosen day's events in one glass card, under its name, as on the canvas.
        return GlassGroup {
            Text(model.heading(for: model.selectedDay).uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.top, Space.s2)
            if entries.isEmpty {
                Text("Nothing on this day.")
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(entries) { entry in
                EventTile(entry: entry, isNext: entry.id == next)
                    .tappable { onOpen(entry) }
            }
        }
    }
}

private struct DayCell: View {
    /// Enough to show a day is busy. The list below has the rest.
    private static let mostMarks = 3

    let day: CalendarDay
    let model: CalendarModel

    var body: some View {
        let theme = Theme.current
        let isToday = day == model.today
        let isSelected = day == model.selectedDay
        let entries = model.entries(on: day)
        VStack(spacing: Space.s1) {
            Text("\(day.day)")
                .font(isToday ? Typeface.headline : Typeface.body)
                .foregroundStyle(isToday ? theme.accentOn.color : theme.textPrimary.color)
                .frame(width: Space.s6, height: Space.s6)
                .background {
                    if isToday {
                        Circle().fill(theme.accent.color)
                    } else if isSelected {
                        Circle().fill(theme.highlight.color)
                    }
                }
            marks(entries)
        }
        .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .top)
        .accessibilityElement(children: .ignore)
        .tappable { model.choose(day) }
        .accessibilityLabel(model.written(day, .dateTime.month(.wide).day().year()))
        .accessibilityValue(entries.isEmpty ? "" : "Has events")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Titles where there's room for them, and quiet dots where there isn't.
    @ViewBuilder private func marks(_ entries: [CalendarEntry]) -> some View {
        let theme = Theme.current
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries.prefix(Self.mostMarks)) { entry in
                Text(entry.title)
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minHeight: Space.s7, alignment: .top)
        .padding(.horizontal, Space.s1)
        #else
        HStack(spacing: Space.s1 / 2) {
            ForEach(entries.prefix(Self.mostMarks)) { _ in
                Circle()
                    .fill(theme.textSecondary.color)
                    .frame(width: Space.s1, height: Space.s1)
            }
        }
        .frame(height: Space.s1)
        #endif
    }
}
