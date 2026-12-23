import SwiftUI
import TotalityUI

struct FocusCard: View {
    let model: ClockModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let session = model.focus.session
        VStack(spacing: Space.s3) {
            // One above the other at the sizes where the words would break.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s2))
            layout {
                Text(session.phase == .focus ? "Focus · Deep work" : "Focus · Break")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GlassChip("Session \(session.number) of \(FocusSession.roundSize)")
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = model.now
                let remaining = FocusSession.remaining(session, at: now)
                VStack(spacing: Space.s2) {
                    Text(ClockMath.duration(remaining))
                        .font(Typeface.heroNumber)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityLabel("Time remaining")
                        .accessibilityValue(ClockMath.length(Int(remaining.rounded(.up))))
                    HStack(spacing: Space.s2) {
                        if session.phase == .rest {
                            segment(fill: FocusSession.progress(session, at: now))
                        } else {
                            ForEach(1...FocusSession.roundSize, id: \.self) { number in
                                segment(fill: fill(for: number, session: session, at: now))
                            }
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            HStack(spacing: Space.s2) {
                let control = primaryControl(session)
                HeaderPill(control.title, systemImage: control.symbol, isProminent: true) {
                    model.changeFocus(control.action)
                }
                HeaderPill("Restart session", systemImage: "arrow.counterclockwise", iconOnly: true) {
                    model.changeFocus(.restart)
                }
                .disabled(session.status == .ready)
            }
            if let issue = model.focusNotificationIssue {
                Text(issue)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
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

    private func fill(for number: Int, session: FocusSession, at now: Date) -> Double {
        if number < session.number { return 1 }
        if number > session.number { return 0 }
        return FocusSession.progress(session, at: now)
    }

    private func segment(fill: Double) -> some View {
        let theme = Theme.current
        return Capsule()
            .fill(theme.highlightStrong.color)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(theme.accent.color)
                        .frame(width: proxy.size.width * fill)
                }
            }
            .frame(height: Space.s1)
    }
}
