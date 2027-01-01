import SwiftUI
import TotalityUI

struct MessagesStateAction {
    let label: String
    let run: () -> Void
}

/// A full-page message, with the one thing that can be done about it.
struct MessagesStateView: View {
    let systemImage: String
    let title: String
    let detail: String
    var busy = false
    var action: MessagesStateAction?

    var body: some View {
        // The glass canvas's empty board (2026-12-02).
        Group {
            if !busy, action == nil {
                EmptyCard(title, systemImage: systemImage, detail: detail)
            } else {
                EmptyCard(title, systemImage: systemImage, detail: detail) {
                    if busy {
                        ProgressView()
                    }
                    if let action {
                        HeaderPill(action.label, isProminent: true, action: action.run)
                    }
                }
            }
        }
        .statePage()
    }
}

/// A short line across the top: offline, or what just went wrong.
struct Banner: View {
    let text: String

    var body: some View {
        let theme = Theme.current
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(theme.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            // A glass card, as every notice on the canvas.
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .transition(.opacity)
    }
}

/// A first letter in place of a photo, for groups without one and for requests, whose sender's profile
/// isn't looked up so the request can't be seen to have been looked at.
struct Initial: View {
    let name: String

    var body: some View {
        let theme = Theme.current
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(Typeface.headline)
            .foregroundStyle(theme.textSecondary.color)
            .fixedIcon()
            .frame(width: Space.s7, height: Space.s7)
            .neumorphic(.raised, in: Circle())
            .accessibilityHidden(true)
    }
}

enum MessagesTime {
    /// A time today, the weekday this week, and the date before that.
    static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
            return days == 1 ? "Yesterday" : date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    /// Search and pins use month names so a day and month cannot be confused.
    static func result(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day
        if let days, (0..<7).contains(days) { return short(date, now: now, calendar: calendar) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
