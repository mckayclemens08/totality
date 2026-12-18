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
                Image(systemName: context.state.gpsLost ? "location.slash" : "figure.hiking")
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
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(Self.title(context)).font(Typeface.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimerText(mode: context.state.mode).font(Typeface.headline)
                }
            } compactLeading: {
                Image(systemName: "timer")
            } compactTrailing: {
                TimerText(mode: context.state.mode).font(Typeface.tileDetail).frame(maxWidth: Space.s8)
            } minimal: {
                Image(systemName: "timer")
            }
            .widgetURL(URL(string: "totality://open/clock"))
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme: Theme = scheme == .dark ? .dark : .light
        let paused = if case .paused = context.state.mode { true } else { false }
        VStack(alignment: .leading, spacing: Space.s2) {
            Text((paused ? "Paused" : "Timer").uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
            HStack(alignment: .firstTextBaseline) {
                Text(ClockTimerLiveActivity.title(context)).font(Typeface.headline).lineLimit(1)
                Spacer()
                TimerText(mode: context.state.mode).font(Typeface.statNumber)
            }
            .foregroundStyle(theme.textPrimary.color)
        }
    }
}
#endif
