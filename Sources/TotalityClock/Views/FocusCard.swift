import SwiftUI
import TotalityUI

struct FocusCard: View {
    let model: ClockModel

    var body: some View {
        let theme = Theme.current
        let session = model.focus.session
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text(session.phase == .focus ? "Focus" : "Break")
                Spacer(minLength: 0)
                Text("\(session.number) of \(FocusSession.roundSize)")
                    .accessibilityLabel("Session \(session.number) of \(FocusSession.roundSize)")
            }
            .font(Typeface.tileDetail)
            .foregroundStyle(theme.textSecondary.color)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let remaining = FocusSession.remaining(session, at: model.now)
                Text(ClockMath.duration(remaining))
                    .font(Typeface.number)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityLabel("Time remaining")
                    .accessibilityValue(ClockMath.length(Int(remaining.rounded(.up))))
            }
            HStack(spacing: Space.s2) {
                let control = primaryControl(session)
                HeaderPill(control.title, systemImage: control.symbol, iconOnly: true, primaryText: true) {
                    model.changeFocus(control.action)
                }
                if session.status != .ready {
                    HeaderPill("Restart session", systemImage: "arrow.counterclockwise", iconOnly: true, primaryText: true) {
                        model.changeFocus(.restart)
                    }
                }
            }
            if let history {
                Text(history)
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let issue = model.focusNotificationIssue {
                Text(issue)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    /// Today's focus, the streak and the week's goal, once a session has ever finished.
    private var history: String? {
        guard !model.focus.completedAt.isEmpty else { return nil }
        let stats = FocusStats.calculate(completedAt: model.focus.completedAt, now: model.now, calendar: model.calendar)
        let hours = stats.todayMinutes / 60
        let minutes = stats.todayMinutes % 60
        let today = hours == 0 ? "\(minutes)m" : "\(hours)h \(minutes)m"
        let days = stats.streakDays == 1 ? "1 day" : "\(stats.streakDays) days"
        return "\(today) today \u{00B7} streak \(days) \u{00B7} week \(stats.weeklyPercent)%"
    }

    private func primaryControl(_ session: FocusSession) -> (title: String, symbol: String, action: FocusSession.Action) {
        let untouched = FocusSession.remaining(session, at: Date()) >= session.duration - 1
        return switch session.status {
        case .ready: ("Start", "play.fill", .start)
        case .running: ("Pause", "pause.fill", .pause)
        // A session paused before any time ran (25:00 of 25:00) hasn't started, so it says Start.
        case .paused: (untouched ? "Start" : "Resume", "play.fill", .resume)
        }
    }
}
