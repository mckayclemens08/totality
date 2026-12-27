import SwiftUI
import TotalityUI

struct MonthView: View {
    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void
    let onNew: () -> Void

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
            VStack(alignment: .leading, spacing: Space.s3) {
                grid
                selectedDay
                if model.selectedDay == model.today { front }
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s4)
        }
        .topScrollFade()
        #endif
    }

    /// Plain rows of seven: a lazy grid in a scroll view misjudged the last week's height, and the
    /// day's list below rode up over it (2026-12-02). A month is never more than 42 cells.
    private var grid: some View {
        let theme = Theme.current
        let days = model.month.monthGrid(in: model.display)
        let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
        return VStack(spacing: Space.s1) {
            #if os(iOS)
            // The month's name and its week, as on the canvas; Today when another day is chosen.
            HStack(spacing: Space.s2) {
                Text(model.title.uppercased())
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Space.s2)
                if model.isShowingToday {
                    GlassChip("Week \(model.selectedWeek)")
                } else {
                    HeaderPill("Today") { withMotion(Motion.snappy) { model.showToday() } }
                }
            }
            .padding(.bottom, Space.s2)
            #endif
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
        // Seven numbers to a row only fit up to here. The day's own list below grows all the way.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        // The month sits in a glass card, as on the canvas.
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    @ViewBuilder private var selectedDay: some View {
        let entries = model.entries(on: model.selectedDay)
        if entries.isEmpty, model.unreadable == 0 {
            if !model.refreshFailed || !model.events.isEmpty {
                EmptyCard(
                    model.selectedDay == model.today ? "No events today" : "No events on this day",
                    systemImage: "calendar"
                ) {
                    HeaderPill("New event", isProminent: true, action: onNew)
                }
            }
        } else {
            populatedDay(entries)
        }
    }

    private func populatedDay(_ entries: [CalendarEntry]) -> some View {
        let theme = Theme.current
        let next = model.nextEntry?.id
        return GlassGroup {
            Text(model.heading(for: model.selectedDay).uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.top, Space.s2)
            if entries.isEmpty {
                Text("No events can be shown for this day.")
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(entries) { entry in
                EventTile(entry: entry, isNext: entry.id == next, now: model.selectedDay == model.today ? model.currentDate : nil)
                    .tappable { onOpen(entry) }
            }
        }
    }
}

extension MonthView {
    /// Under today: tomorrow, the free time left, and what's next after that, as the canvas's front shows.
    @ViewBuilder var front: some View {
        let theme = Theme.current
        SideBySide {
            tomorrowTile
            if let free = model.freeToday {
                StatTile("Free today", value: Self.duration(free), detail: "between events")
            } else {
                StatTile("Free today", value: "All of it", detail: "nothing on", isNumber: false)
            }
        }
        if let coming = model.comingUp {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("COMING UP")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                Text(coming.entry.title)
                    .font(Typeface.tileRow.weight(.medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .padding(.top, Space.s1)
                Text(model.written(coming.day, .dateTime.weekday(.wide).month(.wide).day()))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .accessibilityElement(children: .combine)
            .tappable { onOpen(coming.entry) }
        }
    }

    private var tomorrowTile: some View {
        let entries = model.tomorrowEntries
        let first = entries.filter { !$0.isAllDay }.min { $0.start < $1.start }
        let word = entries.count == 1 ? "event" : "events"
        let detail: String
        if entries.isEmpty {
            detail = "nothing on"
        } else if let first {
            detail = "\(word) · first at \(first.start.formatted(date: .omitted, time: .shortened))"
        } else {
            detail = "\(word) · all day"
        }
        return StatTile("Tomorrow", value: "\(entries.count)", detail: detail)
            .tappable { model.choose(model.tomorrow) }
    }

    /// "3h 20m", or "45m" under an hour.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        if hours == 0 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m"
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
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: Space.s6, minHeight: Space.s6)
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
