import SwiftUI
import TotalityCore
import TotalityUI

/// Day and Week: an hour timeline with one column for each day shown.
struct DayTimelineView: View {
    private static let hourHeight = Space.s8
    private static let gutter = Space.s7
    private static let hours = 0..<24
    /// The timeline opens on the morning, unless today is showing.
    private static let morning = 8

    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void
    let onNew: (CalendarDay, Int) -> Void
    /// A time dragged out, in minutes from midnight.
    let onSpan: (CalendarDay, Int, Int) -> Void
    /// Goes up each time the menu's Now is chosen.
    var nowRequest = 0

    private var days: [CalendarDay] {
        model.visibleDays
    }

    private var currentHour: Int { model.display.component(.hour, from: model.currentDate) }

    private var openingHour: Int {
        let timed = days.flatMap { model.timeline(on: $0) }.filter { !$0.isAllDay }
        let first = timed.map { model.display.component(.hour, from: $0.start) }.min()
        if days.contains(model.today), timed.contains(where: { $0.end >= model.currentDate }) {
            return max(currentHour - 1, 0)
        }
        return max((first ?? Self.morning) - 1, 0)
    }

    var body: some View {
        VStack(spacing: Space.s2) {
            if days.count == 1, !model.unplanned.isEmpty {
                UnplannedTray(model: model, day: days[0])
            }
            if days.count > 1 { headings }
            allDayRow
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hourLabels
                        ForEach(days, id: \.self) { day in
                            DayColumn(
                                day: day, model: model, hourHeight: Self.hourHeight, hours: Self.hours, days: days,
                                onOpen: onOpen, onNew: { onNew(day, $0) }, onSpan: { onSpan(day, $0, $1) }
                            )
                        }
                    }
                    .padding(.leading, Space.s2)
                    .padding(.trailing, Space.s4)
                    .padding(.bottom, Space.s4)
                }
                // Room above the opening hour, so the fade under the header doesn't cut its name.
                .contentMargins(.top, Space.s4, for: .scrollContent)
                .onAppear { proxy.scrollTo(openingHour, anchor: .top) }
                .onChange(of: days) { _, _ in proxy.scrollTo(openingHour, anchor: .top) }
                .onChange(of: nowRequest) {
                    withMotion(Motion.smooth) { proxy.scrollTo(currentHour, anchor: .center) }
                }
                .topScrollFade()
            }
            // An hour is one height whatever the text size, so its words stop growing where they'd be cut off.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .task(id: days) { await model.loadLinked(days: days) }
    }

    private var headings: some View {
        let theme = Theme.current
        return HStack(spacing: 0) {
            Color.clear.frame(width: Self.gutter, height: 0)
            ForEach(days, id: \.self) { day in
                let isToday = day == model.today
                VStack(spacing: Space.s1) {
                    Text(model.written(day, .dateTime.weekday(.abbreviated)))
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                    Text("\(day.day)")
                        .font(Typeface.headline)
                        .foregroundStyle(isToday ? theme.accent.color : theme.textPrimary.color)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.written(day, .dateTime.weekday(.wide).month(.wide).day()))
                .tappable {
                    model.select(day)
                    model.mode = .day
                }
            }
        }
        .padding(.leading, Space.s2)
        .padding(.trailing, Space.s4)
    }

    @ViewBuilder private var allDayRow: some View {
        let columns = days.map { day in model.timeline(on: day).filter(\.isAllDay) }
        if columns.contains(where: { !$0.isEmpty }) {
            HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(width: Self.gutter, height: 0)
                ForEach(Array(columns.enumerated()), id: \.offset) { _, entries in
                    VStack(alignment: .leading, spacing: Space.s1) {
                        ForEach(entries) { entry in
                            GlassChip(entry.title).tappable {
                                if case .linked(let item) = entry.source, item.module != nil { model.onOpenLinked?(item) } else { onOpen(entry) }
                            }
                            .eventHoldMenu(entry, model: model)
                        }
                    }
                    .padding(.horizontal, Space.s1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.leading, Space.s2)
        .padding(.trailing, Space.s4)
        }
    }

    private var hourLabels: some View {
        let theme = Theme.current
        return VStack(spacing: 0) {
            ForEach(Self.hours, id: \.self) { hour in
                Text(hour == 0 ? "" : hourName(hour))
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: Self.gutter, height: Self.hourHeight, alignment: .top)
                    .accessibilityHidden(true)
                    .id(hour)
            }
        }
    }

    private func hourName(_ hour: Int) -> String {
        let day = model.selectedDay.start(in: model.display)
        guard let date = model.display.date(bySettingHour: hour, minute: 0, second: 0, of: day) else { return "" }
        return model.written(date, .dateTime.hour())
    }
}

private struct DayColumn: View {
    let day: CalendarDay
    let model: CalendarModel
    let hourHeight: CGFloat
    let hours: Range<Int>
    let days: [CalendarDay]
    let onOpen: (CalendarEntry) -> Void
    let onNew: (Int) -> Void
    let onSpan: (Int, Int) -> Void
    @State private var dropHour: Int?
    @State private var span: (from: Int, to: Int)?

    /// Hold, then drag, to make an event as long as the drag.
    private func stretch(from hour: Int) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag?) = value else { return }
                span = minutes(of: drag, from: hour)
            }
            .onEnded { value in
                span = nil
                guard case .second(true, let drag?) = value, abs(drag.translation.height) > Space.s2 else { return }
                let chosen = minutes(of: drag, from: hour)
                onSpan(chosen.from, chosen.to)
            }
    }

    private func minutes(of drag: DragGesture.Value, from hour: Int) -> (from: Int, to: Int) {
        let start = hour * 60 + Int(drag.startLocation.y / hourHeight * 60)
        let end = start + Int(drag.translation.height / hourHeight * 60)
        return (max(0, min(start, end)), min(24 * 60, max(start, end)))
    }

    private func open(_ entry: CalendarEntry) {
        if case .linked(let item) = entry.source, item.module != nil { model.onOpenLinked?(item) } else { onOpen(entry) }
    }

    private func position(_ minute: Int) -> CGFloat {
        CGFloat(minute) / 60 * hourHeight
    }

    var body: some View {
        let theme = Theme.current
        let next = model.nextEntry?.id
        let blocks = TimelineLayout.blocks(for: model.timeline(on: day), on: day, in: model.display)
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(hours, id: \.self) { hour in
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(theme.textPrimary.color.opacity(0.08))
                                .frame(height: Space.hairline)
                            Spacer(minLength: 0)
                        }
                        .frame(height: hourHeight)
                        .background(dropHour == hour ? theme.accent.color.opacity(Glass.chip) : Color.clear)
                        .accessibilityLabel("New event on \(model.written(day, .dateTime.weekday(.wide).month(.wide).day())) at \(hour):00")
                        .tappable { onNew(hour) }
                        .gesture(stretch(from: hour))
                        // A task dragged from the tray gets this time (step 4).
                        .dropDestination(for: String.self) { ids, location in
                            guard let id = ids.first else { return false }
                            let minute = hour * 60 + Int(location.y / hourHeight * 60)
                            Task { await model.plan(id, on: day, atMinute: minute, days: days) }
                            return true
                        } isTargeted: { dropHour = $0 ? hour : (dropHour == hour ? nil : dropHour) }
                    }
                }
                if let span {
                    RoundedRectangle(cornerRadius: Radius.sm)
                        .fill(theme.accent.color.opacity(Glass.chip))
                        .frame(height: max(position(span.to - span.from), Space.s2))
                        .offset(y: position(span.from))
                        .allowsHitTesting(false)
                }
                ForEach(blocks) { block in
                    let width = geometry.size.width / CGFloat(block.columns)
                    let height = position(block.endMinute - block.startMinute)
                    TimelineTile(entry: block.entry, isNext: block.entry.id == next, detail: model.detail(of: block.entry))
                    .padding(Space.s1 / 2)
                    .frame(width: width, height: height)
                    // A short block answers a finger-sized tap around it.
                    .contentShape(Rectangle().inset(by: min(0, (height - Metric.headerButton) / 2)))
                    .onTapGesture { open(block.entry) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(block.entry) }
                    .eventHoldMenu(block.entry, model: model)
                    .offset(x: width * CGFloat(block.column), y: position(block.startMinute))
                }
                if day == model.today {
                    SwiftUI.TimelineView(.everyMinute) { context in
                        if model.display.isDate(context.date, inSameDayAs: day.start(in: model.display)) {
                            HStack(spacing: 0) {
                                Circle()
                                    .fill(theme.accent.color)
                                    .frame(width: Metric.pageDot, height: Metric.pageDot)
                                Rectangle()
                                    .fill(theme.accent.color.opacity(0.48))
                                    .frame(height: Space.hairline)
                            }
                            .offset(y: position(TimelineLayout.minute(of: context.date, on: day, in: model.display)))
                            .accessibilityLabel("Current time")
                            .accessibilityValue(model.written(context.date, .dateTime.hour().minute()))
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(height: hourHeight * CGFloat(hours.count))
        .frame(maxWidth: .infinity)
    }
}

private struct TimelineTile: View {
    let entry: CalendarEntry
    let isNext: Bool
    let detail: String

    private var isTask: Bool {
        if case .linked(let item) = entry.source { item.module != nil } else { false }
    }

    var body: some View {
        EventRowCard(entry: entry, detail: detail, isCompact: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .background(entry.fillColor(Theme.current), in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityValue(isNext ? "Next event" : "")
            .accessibilityHint(isTask ? "Opens where it lives" : "")
    }
}

/// "No time yet": tasks planned for the day, to drag onto an hour (step 4 board). Dropping blocks the time
/// on Totality's calendar only.
private struct UnplannedTray: View {
    let model: CalendarModel
    let day: CalendarDay

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Not planned yet, drag to a time")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    ForEach(model.unplanned) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.title)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                            if let detail = item.detail {
                                Text(detail)
                                    .font(Typeface.micro)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, Space.s2)
                        .background(theme.textPrimary.color.opacity(Glass.chip), in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                        .draggable(item.id) {
                            Text(item.title).font(Typeface.caption).padding(Space.s2)
                        }
                        .accessibilityLabel("\(item.title), no time yet")
                        .accessibilityHint("Drag onto an hour to give it that time")
                    }
                }
                .padding(.vertical, Space.s2)
            }
            .scrollClipDisabled()
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .padding(.horizontal, Space.s4)
    }
}
