import SwiftUI
import TotalityCore
import TotalityUI

/// Three days side by side, each its events as cards, with no hour grid. A day's name opens that day's
/// timeline, and the empty space under its cards starts an event on it.
struct DayColumnsView: View {
    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void
    let onNew: (CalendarDay, Int) -> Void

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
                        VStack(spacing: Space.s2) {
                            LazyVStack(spacing: Space.s2) {
                                ForEach(model.timeline(on: day)) { entry in card(entry) }
                            }
                            room(day)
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

    /// The empty space under a day's cards. An exact hour is picked on the day's own page or in the event.
    private func room(_ day: CalendarDay) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton * 4)
            .accessibilityElement()
            .accessibilityLabel("New event on \(model.written(day, .dateTime.weekday(.wide).month(.wide).day()))")
            .tappable { onNew(day, 9) }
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
                if !model.openLinked(entry) { onOpen(entry) }
            }
            .eventHoldMenu(entry, model: model)
    }
}
