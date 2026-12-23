import SwiftUI
import TotalityUI

/// One event on a list: its time, then a raised card. Every event is raised and readable, wherever it
/// comes from.
struct EventTile: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: CalendarEntry
    let isNext: Bool
    /// Given on the day card, where each row ends with Done, "in 40 min" or its time, as on the canvas.
    var now: Date?

    private var isOwn: Bool {
        if case .own = entry.source { true } else { false }
    }

    private var time: String {
        entry.isAllDay ? "All day" : entry.start.formatted(date: .omitted, time: .shortened)
    }

    private var caption: String {
        var parts: [String] = []
        // "7:00 – 7:45 AM", as on the canvas.
        if !entry.isAllDay, entry.end > entry.start {
            parts.append((entry.start..<entry.end).formatted(.interval.hour().minute()))
        }
        if case .device(let event) = entry.source, !event.calendarTitle.isEmpty { parts.append(event.calendarTitle) }
        if !entry.location.isEmpty { parts.append(entry.location) }
        return parts.joined(separator: " · ")
    }

    /// The range already says when ("9:00 – 9:15 AM · Zoom"). Without one, the start or "All day" leads.
    private var subtitle: String {
        if caption.isEmpty { return time }
        return entry.isAllDay || entry.end <= entry.start ? "\(time) · \(caption)" : caption
    }

    private var isOver: Bool {
        guard let now else { return false }
        return entry.end <= now && !entry.isAllDay
    }

    /// Done, "Now", "in 40 min" within the hour, or else the start time.
    private var status: String? {
        guard let now else { return nil }
        if entry.isAllDay { return "All day" }
        if entry.end <= now { return "Done" }
        if entry.start <= now { return "Now" }
        return EventTiming.countdown(to: entry.start, from: now)
            ?? entry.start.formatted(date: .omitted, time: .shortened)
    }

    private var isSoon: Bool {
        guard let status else { return false }
        return status == "Now" || status.hasPrefix("in ")
    }

    var body: some View {
        let theme = Theme.current
        // A row of the day's glass card, as on the canvas (2026-12-02): a thin bar, the event and its
        // time, and where it stands. Bars of events that are over are faint.
        HStack(spacing: Space.s3) {
            Capsule()
                .fill(isOver ? theme.textPrimary.color.opacity(Glass.chip * 3) : theme.textPrimary.color)
                .frame(width: Space.s1 - Space.hairline, height: Space.s6 + Space.s1 / 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(entry.title)
                    .font(Typeface.tileRow.weight(.medium))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                Text(subtitle)
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                if typeSize.isAccessibilitySize { standing }
            }
            Spacer(minLength: Space.s2)
            if !typeSize.isAccessibilitySize { standing }
        }
        .padding(.vertical, Space.s2 + Space.s1 / 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isNext ? "Next event" : "")
    }

    /// Beside the event, and under it at the largest sizes.
    @ViewBuilder private var standing: some View {
        if let status {
            if isSoon {
                GlassChip(status)
            } else {
                Text(status)
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        } else if isNext {
            GlassChip("Next")
        }
    }
}

extension View {
    /// For anything a swipe can cross. A Button also fires when a swipe ends on it, so swiping to the
    /// next day would open what the finger happened to pass over. A tap gesture gives way to the drag.
    func tappable(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }

    /// Blocks on the day timeline. None are pressed in: that look read as an old text box.
    func eventSurface<S: Shape>(isOwn: Bool, in shape: S) -> some View {
        neumorphic(.subtle, in: shape)
    }
}
