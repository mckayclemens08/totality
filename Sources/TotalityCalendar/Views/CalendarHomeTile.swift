import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Calendar's small Home card (HOME-17, HOME-06).
public struct CalendarHomeCopy: Codable, Equatable, Sendable {
    public let timeText: String
    public let title: String
    public let detail: String
    public let isEmpty: Bool
    public let target: NotificationTarget?

    public init(timeText: String, title: String, detail: String, isEmpty: Bool, target: NotificationTarget?) {
        self.timeText = timeText
        self.title = title
        self.detail = detail
        self.isEmpty = isEmpty
        self.target = target
    }

    public func owned(by owner: String?) -> CalendarHomeCopy {
        CalendarHomeCopy(timeText: timeText, title: title, detail: detail, isEmpty: isEmpty, target: target?.owned(by: owner))
    }
}

/// Shared small Calendar card used by both live `CalendarHomeTile` and saved `SavedCalendarHomeTile`.
struct CalendarSmallCard: View {
    let timeText: String
    let title: String
    let detail: String
    let isEmpty: Bool
    let timeLabel: String
    let eventLabel: String?
    let onTapTime: (() -> Void)?
    let onTapEvent: (() -> Void)?

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: 0) {
            TileHeader("Calendar", systemImage: "calendar")
            if !isEmpty {
                let timeView = Text(timeText)
                    .font(.custom("Geist", size: 38, relativeTo: .largeTitle).weight(.light))
                    .tracking(-1.0)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.top, Space.s2)
                if let onTapTime {
                    timeView.tileLink(timeLabel, action: onTapTime)
                } else {
                    timeView
                }
                Spacer(minLength: Space.s2)
                let eventCard = HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(theme.eventBar.color)
                        .frame(width: 4)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.custom("Geist", size: 13, relativeTo: .footnote))
                                .foregroundStyle(theme.eventDetail.color)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .padding(.trailing, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.eventFill.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let onTapEvent, let eventLabel {
                    eventCard.tileLink(eventLabel, action: onTapEvent)
                } else {
                    eventCard
                }
            } else {
                let dayView = Text(timeText)
                    .font(.custom("Geist", size: 52, relativeTo: .largeTitle).weight(.light))
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.top, Space.s2)
                if let onTapTime {
                    dayView.tileLink(timeLabel, action: onTapTime)
                } else {
                    dayView
                }
                Spacer(minLength: Space.s2)
                Text(title.isEmpty ? "Nothing today" : title)
                    .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
    }
}

/// Saved Calendar Home tile rendering the exact live card layout with direct target navigation.
public struct SavedCalendarHomeTile: View {
    private let copy: CalendarHomeCopy
    private let owner: String
    private let onOpenTarget: @MainActor (NotificationTarget) -> Void

    public init(
        copy: CalendarHomeCopy,
        owner: String,
        onOpenTarget: @escaping @MainActor (NotificationTarget) -> Void
    ) {
        self.copy = copy
        self.owner = owner
        self.onOpenTarget = onOpenTarget
    }

    public var body: some View {
        let target = copy.target?.owned(by: owner)
        let action: (() -> Void)? = target.map { t in { onOpenTarget(t) } }
        CalendarSmallCard(
            timeText: copy.timeText,
            title: copy.title,
            detail: copy.detail,
            isEmpty: copy.isEmpty,
            timeLabel: copy.isEmpty ? copy.title : "Open \(copy.title)",
            eventLabel: copy.isEmpty ? nil : "Next: \(copy.title)",
            onTapTime: action,
            onTapEvent: action
        )
        .tilePadding()
    }
}

extension CalendarModel {
    public var homeCopy: CalendarHomeCopy? {
        guard phase == .ready else { return nil }
        if let next = nextEntry ?? entries(on: today).first(where: { $0.isAllDay }) {
            let time = next.isAllDay ? String(today.day) : HomeTime.compact(next.start, in: display)
            let detail = CalendarHomeTile.relativeSubtitle(for: next, model: self)
            return CalendarHomeCopy(
                timeText: time,
                title: next.title,
                detail: detail,
                isEmpty: false,
                target: NotificationTarget(module: .calendar, kind: "event", item: next.id)
            )
        }
        return CalendarHomeCopy(
            timeText: "\(today.day)",
            title: "Nothing today",
            detail: "",
            isEmpty: true,
            target: nil
        )
    }
}

/// The Calendar's home tile at each size (redesign, 2026-11-17). Small is today's date and the next
/// event. Medium lists what's coming, the next one on the soft accent. Large has this week across the
/// top, today on the accent, and what's coming under it, as much as fits. A day opens that day, and an
/// event opens itself.
public struct CalendarHomeTile: View {
    private static let mostRows = 8

    private let model: CalendarModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    /// `onOpen` brings the Calendar up after a day or an event has been asked for.
    public init(model: CalendarModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    func open(_ target: CalendarModel.Target) {
        model.request(target)
        onOpen()
    }

    /// What's still to come, from today on: today's all-day events, then timed ones not yet over.
    private var upcoming: [CalendarEntry] {
        let current = model.currentDate
        return model.schedule.flatMap { day, entries in
            entries.filter { day == model.today ? ($0.isAllDay || $0.end > current) : true }
        }
    }

    public var body: some View {
        Group {
            switch size {
            case .small: small
            case .medium: medium
            case .large: large
            }
        }
        .tilePadding()
    }

    // MARK: Small: next event time large and colored event block (approved mockup, 2026-12-26)

    private var small: some View {
        if let next = homeEntry {
            CalendarSmallCard(
                timeText: homeValue(for: next),
                title: next.title,
                detail: Self.relativeSubtitle(for: next, model: model),
                isEmpty: false,
                timeLabel: "Open \(next.title)",
                eventLabel: "Next: \(next.title)",
                onTapTime: { open(.entry(next)) },
                onTapEvent: { open(.entry(next)) }
            )
        } else {
            CalendarSmallCard(
                timeText: "\(model.today.day)",
                title: "Nothing today",
                detail: "",
                isEmpty: true,
                timeLabel: model.heading(for: model.today),
                eventLabel: nil,
                onTapTime: { open(.day(model.today)) },
                onTapEvent: nil
            )
        }
    }

    // Keep timed events first. An all-day-only calendar still has something to open today.
    var homeEntry: CalendarEntry? {
        model.nextEntry ?? model.entries(on: model.today).first(where: { $0.isAllDay })
    }

    func homeValue(for entry: CalendarEntry) -> String {
        entry.isAllDay ? String(model.today.day) : HomeTime.compact(entry.start, in: model.display)
    }

    static func relativeSubtitle(for entry: CalendarEntry, model: CalendarModel) -> String {
        let first = entry.dayBounds(in: model.display).first
        if entry.isAllDay {
            return first <= model.today ? "All day" : model.written(first, .dateTime.weekday(.wide))
        }
        let current = model.currentDate
        if entry.start <= current { return "Now" }
        let minutes = max(1, Int((entry.start.timeIntervalSince(current) / 60).rounded(.up)))
        if minutes < 60 { return "In \(minutes) minute\(minutes == 1 ? "" : "s")" }
        if first == model.today {
            let hours = minutes / 60
            return "In \(hours) hour\(hours == 1 ? "" : "s")"
        }
        return model.written(first, .dateTime.weekday(.wide))
    }

    // MARK: Medium: what's coming

    private var medium: some View {
        VStack(alignment: .leading, spacing: Metric.tileItemGap) {
            TileHeader("Calendar · \(model.written(model.today, .dateTime.weekday(.wide).day()))", systemImage: "calendar")
            fitting(3)
        }
    }

    // MARK: Large: this week, then what's coming

    private var large: some View {
        VStack(alignment: .leading, spacing: Metric.tileItemGap) {
            TileHeader("Calendar · \(model.written(model.today, .dateTime.month(.wide)))", systemImage: "calendar")
            week
            fitting(Self.mostRows)
        }
    }

    /// As many of what's coming as fit, up to `limit`, so the tile has no empty bottom.
    @ViewBuilder private func fitting(_ limit: Int) -> some View {
        let shown = Array(upcoming.prefix(limit))
        if shown.isEmpty {
            Spacer(minLength: Space.s2)
            TileCalm("Nothing coming up")
        } else {
            let next = model.nextEntry
            TileList(shown, spacing: Space.s2 + Space.s1 / 4, sparseDetail: "Nothing else coming up") { entry in
                card(entry, isNext: entry.id == next?.id)
            }
        }
    }

    private var week: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s1 / 2) {
            ForEach(Array(model.thisWeek.enumerated()), id: \.offset) { index, day in
                let isToday = day == model.today
                VStack(spacing: 0) {
                    Text(model.weekdayLetters[index])
                        .font(Typeface.micro)
                        .foregroundStyle(isToday ? theme.accentOn.color : theme.textSecondary.color)
                    Text("\(day.day)")
                        .font(Typeface.callout.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isToday ? theme.accentOn.color : theme.textPrimary.color)
                }
                .padding(.vertical, Space.s1 + Space.s1 / 2)
                .frame(maxWidth: .infinity)
                .background {
                    if isToday {
                        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(theme.accent.color)
                    }
                }
                .tileLink(model.heading(for: day)) { open(.day(day)) }
            }
        }
    }

    private func card(_ entry: CalendarEntry, isNext: Bool) -> some View {
        EventCard(entry: entry, detail: detail(entry, isNext: isNext),
                  time: entry.isAllDay ? "All day" : entry.start.formatted(date: .omitted, time: .shortened),
                  isNext: isNext)
            .tileLink(entry.title) { open(.entry(entry)) }
    }

    /// Under the title: where it is, and for the next one, how soon.
    private func detail(_ entry: CalendarEntry, isNext: Bool) -> String {
        let place = entry.location.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = place.isEmpty ? [] : [place]
        if isNext, !entry.isAllDay {
            let current = model.currentDate
            if entry.start <= current {
                parts.append("now")
            } else if entry.start.timeIntervalSince(current) < 60 * 60 * 12 {
                parts.append("in " + Self.soon(entry.start.timeIntervalSince(current)))
            }
        }
        let first = entry.dayBounds(in: model.display).first
        if first != model.today, !(entry.isAllDay && entry.days(in: model.display).contains(model.today)) {
            parts.insert(model.written(first, .dateTime.weekday(.abbreviated)), at: 0)
        }
        return parts.joined(separator: " · ")
    }

    /// "25 min" or "3 h".
    static func soon(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded(.up)))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h"
    }

    private func when(_ entry: CalendarEntry) -> String {
        let first = entry.dayBounds(in: model.display).first
        if entry.isAllDay {
            return first <= model.today ? "All day" : "\(model.written(first, .dateTime.weekday(.abbreviated))) · All day"
        }
        if entry.start <= model.currentDate { return "Now" }
        let time = entry.start.formatted(date: .omitted, time: .shortened)
        if first == model.today { return time }
        return "\(model.written(first, .dateTime.weekday(.abbreviated))) \(time)"
    }
}

/// One event as a card: the next one on the soft accent with an accent dot, the rest raised.
private struct EventCard: View {
    let entry: CalendarEntry
    let detail: String
    let time: String
    let isNext: Bool

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.sm + Space.s1 / 2, style: .continuous)
        HStack(spacing: Metric.tileItemGap) {
            Circle()
                .fill(isNext ? theme.accent.color : theme.textTertiary.color)
                .frame(width: Space.s2, height: Space.s2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.title)
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                if !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .lineLimit(1)
            Spacer(minLength: Space.s1)
            Text(time)
                .font(Typeface.tileDetail)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
        }
        .padding(.horizontal, Metric.tileItemGap)
        .padding(.vertical, Space.s2 + Space.s1 / 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A flat wash of the page colour, as on the canvas, or the accent wash for what's next.
        .background(isNext ? theme.highlight.color : theme.bg.color, in: shape)
    }
}
