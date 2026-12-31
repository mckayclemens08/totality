import ActivityKit
import AppIntents
import SwiftUI
import TotalityCore
import TotalityUI
import WidgetKit
#if canImport(AlarmKit)
import AlarmKit
#endif

/// Recording a hike (mockup screen 19): distance, moving time, Pause, and Open hike.
struct HikeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HikeActivityAttributes.self) { context in
            HikeCard(title: context.attributes.title, state: context.state)
                .padding(Space.s4)
                .widgetURL(URL(string: "totality://open/hiking"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.state.distance).font(Typeface.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HikeClock(state: context.state).font(Typeface.headline)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HikeButtons(state: context.state)
                }
            } compactLeading: {
                Image(systemName: context.state.saveProblem != nil ? "exclamationmark.triangle" : context.state.gpsLost ? "location.slash" : "figure.hiking")
            } compactTrailing: {
                Text(context.state.distance).font(Typeface.tileDetail)
            } minimal: {
                Image(systemName: "figure.hiking")
            }
            .widgetURL(URL(string: "totality://open/hiking"))
        }
    }
}

private struct HikeClock: View {
    let state: HikeActivityAttributes.ContentState
    var body: some View {
        if let since = state.runningSince, !state.isPaused {
            Text(timerInterval: since...Date.distantFuture, countsDown: false)
                .monospacedDigit()
        } else {
            Text(Duration.seconds(state.pausedSeconds).formatted(.time(pattern: .hourMinuteSecond)))
                .monospacedDigit()
        }
    }
}

private struct HikeButtons: View {
    let state: HikeActivityAttributes.ContentState
    var body: some View {
        HStack(spacing: Space.s3) {
            Button(intent: ToggleHikePauseIntent()) {
                Label(state.isPaused ? "Resume" : "Pause", systemImage: state.isPaused ? "play.fill" : "pause.fill")
                    .font(Typeface.tileDetail.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            Link(destination: URL(string: "totality://open/hiking")!) {
                Text("Open hike")
                    .font(Typeface.tileDetail.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct HikeCard: View {
    let title: String
    let state: HikeActivityAttributes.ContentState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme: Theme = scheme == .dark ? .dark : .light
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack {
                Text((state.isPaused ? "Paused" : "Recording").uppercased())
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                Spacer()
                if state.gpsLost {
                    Label("GPS lost", systemImage: "location.slash")
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if let problem = state.saveProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.danger.color)
            }
            Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: Space.s5) {
                Text(state.distance).font(Typeface.statNumber)
                HikeClock(state: state).font(Typeface.statNumber)
            }
            .foregroundStyle(theme.textPrimary.color)
            HikeButtons(state: state).foregroundStyle(theme.textPrimary.color)
        }
    }
}

#if canImport(AlarmKit)
/// A Clock timer counting down, or paused. Pause and Resume come from AlarmKit's own buttons.
@available(iOS 26, *)
struct ClockTimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<ClockAlarmMetadata>.self) { context in
            TimerCard(context: context)
                .padding(Space.s4)
                .widgetURL(URL(string: "totality://open/clock"))
        } dynamicIsland: { context in
            countdownIsland(
                title: Self.title(context), time: TimerText(mode: context.state.mode),
                compact: TimerText(mode: context.state.mode), buttons: EmptyView()
            )
        }
    }

    static func title(_ context: ActivityViewContext<AlarmAttributes<ClockAlarmMetadata>>) -> String {
        switch context.state.mode {
        case .paused: String(localized: context.attributes.presentation.paused?.title ?? "Timer")
        default: String(localized: context.attributes.presentation.countdown?.title ?? "Timer")
        }
    }
}

@available(iOS 26, *)
private struct TimerText: View {
    let mode: AlarmPresentationState.Mode
    var body: some View {
        switch mode {
        case .countdown(let countdown):
            Text(timerInterval: Date.now...max(Date.now, countdown.fireDate), countsDown: true).monospacedDigit()
        case .paused(let paused):
            let left = max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration)
            Text(Duration.seconds(left).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
        default:
            Text("0:00")
        }
    }
}

@available(iOS 26, *)
private struct TimerCard: View {
    let context: ActivityViewContext<AlarmAttributes<ClockAlarmMetadata>>

    var body: some View {
        let paused = if case .paused = context.state.mode { true } else { false }
        CountdownCard(
            kicker: paused ? "Paused" : "Timer", title: ClockTimerLiveActivity.title(context),
            time: TimerText(mode: context.state.mode), detail: nil, buttons: EmptyView()
        )
    }
}
#endif

// MARK: The countdown card a Clock timer and a Focus round share

private struct CountdownCard<Time: View, Buttons: View>: View {
    let kicker: String
    let title: String
    let time: Time
    let detail: String?
    let buttons: Buttons
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme: Theme = scheme == .dark ? .dark : .light
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(kicker.uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Typeface.headline).lineLimit(1)
                Spacer()
                time.font(Typeface.statNumber).multilineTextAlignment(.trailing)
            }
            .foregroundStyle(theme.textPrimary.color)
            if let detail {
                Text(detail).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            }
            buttons
        }
    }
}

private func countdownIsland<Time: View, Compact: View, Buttons: View>(
    title: String, time: Time, compact: Compact, buttons: Buttons
) -> DynamicIsland {
    DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
            Text(title).font(Typeface.headline).lineLimit(1)
        }
        DynamicIslandExpandedRegion(.trailing) {
            time.font(Typeface.headline).multilineTextAlignment(.trailing)
        }
        DynamicIslandExpandedRegion(.bottom) { buttons }
    } compactLeading: {
        Image(systemName: "timer")
    } compactTrailing: {
        compact.font(Typeface.tileDetail).frame(maxWidth: Space.s8)
    } minimal: {
        Image(systemName: "timer")
    }
    .widgetURL(URL(string: "totality://open/clock"))
}

// MARK: Focus

/// A Focus session or its break. Once a session's end passes, iOS marks the card stale and it shows the
/// break, so it stays right with the app closed.
struct FocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            let shown = FocusShown(context.state, isStale: context.isStale)
            CountdownCard(
                kicker: shown.kicker, title: shown.title, time: FocusTime(shown: shown), detail: shown.detail,
                buttons: FocusButtons(shown: shown, owner: context.attributes.owner)
            )
            .padding(Space.s4)
            .widgetURL(URL(string: "totality://open/clock"))
        } dynamicIsland: { context in
            let shown = FocusShown(context.state, isStale: context.isStale)
            return countdownIsland(
                title: shown.title, time: FocusTime(shown: shown), compact: FocusTime(shown: shown),
                buttons: FocusButtons(shown: shown, owner: context.attributes.owner)
            )
        }
    }
}

private struct FocusShown {
    let title: String
    let kicker: String
    let endsAt: Date?
    let pausedSeconds: TimeInterval
    let isOver: Bool
    let detail: String?

    init(_ state: FocusActivityAttributes.ContentState, isStale: Bool) {
        let paused = state.endsAt == nil
        let movedOn = isStale && !paused && !state.isBreak
        let isBreak = state.isBreak || movedOn
        isOver = isStale && !paused && state.isBreak
        title = isOver ? "Break complete" : isBreak ? "Break" : "Focus"
        kicker = (paused ? "Paused \u{00B7} " : "") + "\(state.number) of \(state.rounds)"
        endsAt = movedOn ? state.breakEndsAt : state.endsAt
        pausedSeconds = state.pausedSeconds
        detail = isOver ? nil : endsAt.map { "Ends at \($0.formatted(date: .omitted, time: .shortened))" }
    }
}

private struct FocusTime: View {
    let shown: FocusShown
    var body: some View {
        if shown.isOver {
            Text("0:00")
        } else if let end = shown.endsAt {
            Text(timerInterval: Date.now...max(Date.now, end), countsDown: true).monospacedDigit()
        } else {
            Text(Duration.seconds(shown.pausedSeconds).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
        }
    }
}

private struct FocusButtons: View {
    let shown: FocusShown
    let owner: String?

    var body: some View {
        if !shown.isOver {
            HStack(spacing: Space.s2) {
                Button(intent: FocusControlIntent(stops: false, owner: owner)) {
                    Label(shown.endsAt == nil ? "Resume" : "Pause", systemImage: shown.endsAt == nil ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                Button(intent: FocusControlIntent(stops: true, owner: owner)) {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
            }
            .font(Typeface.tileDetail)
            .tint(.primary)
        }
    }
}
