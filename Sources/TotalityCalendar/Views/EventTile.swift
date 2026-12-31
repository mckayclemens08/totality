import SwiftUI
import TotalityUI

/// Whose an event is, told by colour: the colour is on the event and nowhere else.
extension CalendarEntry {
    func barColor(_ theme: Theme) -> Color {
        switch source {
        case .own: theme.eventBar.color
        case .device: theme.blue.color
        case .linked(let item): item.module == nil ? theme.blue.color : theme.pine.color
        }
    }

    func fillColor(_ theme: Theme) -> Color {
        if case .own = source { return theme.eventFill.color }
        return theme.textPrimary.color.opacity(Glass.chip)
    }
}

/// One event: a tinted card with its colour down the leading edge, its name and when. The same card on
/// the month's list, Coming up, the timeline and the three days.
struct EventRowCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: CalendarEntry
    let detail: String
    /// Narrow columns and timeline blocks: the card fills what it's given and clips.
    var isCompact = false

    var body: some View {
        let theme = Theme.current
        HStack(alignment: .top, spacing: isCompact ? Space.s2 : Space.s3) {
            Capsule()
                .fill(entry.barColor(theme))
                .frame(width: Space.s1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(entry.title)
                    .font(Typeface.tileRow.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                Text(detail)
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.eventDetail.color)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, isCompact ? Space.s2 : Space.s4)
        .padding(.vertical, isCompact ? Space.s2 : Space.s3)
        .fixedSize(horizontal: false, vertical: !isCompact)
    }
}

struct EventTile: View {
    let entry: CalendarEntry
    let isNext: Bool
    let detail: String

    var body: some View {
        EventRowCard(entry: entry, detail: detail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(entry.fillColor(Theme.current), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityValue(isNext ? "Next event" : "")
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
}
