import SwiftUI
import TotalityCore
import TotalityUI

/// Three days side by side, each its events as cards. A day's name opens that day's timeline, and the
/// empty space under its cards starts an event on it.
struct DayColumnsView: View {
    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void
    let onNew: (CalendarDay) -> Void

    var body: some View {
        let theme = Theme.current
        let days = model.visibleDays
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                ForEach(days, id: \.self) { day in heading(day) }
            }
            .padding(.horizontal, Space.s4)
            ScrollView {
                HStack(alignment: .top, spacing: Space.s2) {
                    ForEach(days, id: \.self) { day in
                        LazyVStack(spacing: Space.s2) {
                            ForEach(model.timeline(on: day)) { entry in card(entry) }
                            Color.clear
                                .frame(height: Space.s8 * 2)
                                .accessibilityElement()
                                .accessibilityLabel("New event on \(model.written(day, .dateTime.weekday(.wide).month(.wide).day()))")
                                .tappable { onNew(day) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
        }
        .foregroundStyle(theme.textPrimary.color)
        // Three to a row only fit up to here. A day's own page grows further.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .task(id: days) { await model.loadLinked(days: days) }
    }

    private func heading(_ day: CalendarDay) -> some View {
        HStack(spacing: Space.s1) {
            Text("\(model.written(day, .dateTime.weekday(.abbreviated))) \(day.day)")
                .font(Typeface.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if let forecast = model.forecasts[day] {
                Image(systemName: forecast.systemImage)
                    .foregroundStyle(Theme.current.blue.color)
                    .accessibilityLabel(forecast.spoken)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .tappable {
            model.select(day)
            model.mode = .day
        }
    }

    private func card(_ entry: CalendarEntry) -> some View {
        EventRowCard(entry: entry, detail: model.shortTime(of: entry), isCompact: true)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(entry.fillColor(Theme.current), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .accessibilityElement(children: .combine)
            .tappable {
                if case .linked(let item) = entry.source, item.module != nil { model.onOpenLinked?(item) } else { onOpen(entry) }
            }
    }
}
