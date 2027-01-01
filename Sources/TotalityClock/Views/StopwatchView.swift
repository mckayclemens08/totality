import SwiftUI
import TotalityUI

/// Start, lap, stop and reset, with the laps listed and the fastest and slowest marked. It's a start time,
/// so it keeps counting with the app closed, and the laps sync.
struct StopwatchView: View {
    let model: ClockModel
    let onBack: () -> Void

    var body: some View {
        let watch = model.stopwatch
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Stopwatch", backTitle: "Back", onBack: onBack) { EmptyView() }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                VStack(spacing: Space.s4) {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !watch.isRunning)) { context in
                        let now = watch.isRunning && !model.isSample ? context.date : model.now
                        Text(ClockMath.duration(watch.elapsed(at: now), hundredths: true))
                            .font(Typeface.heroNumber)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity)
                            .padding(.top, Space.s5)
                            .padding(.bottom, watch.isReset ? Space.s5 : 0)
                        if !watch.isReset {
                            Text("Lap \(ClockMath.duration(watch.currentLap(at: now), hundredths: true))")
                                .font(Typeface.callout)
                                .monospacedDigit()
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    HStack(spacing: Space.s3) {
                        if watch.isRunning {
                            ClockButton(title: "Lap") { Task { await model.lap() } }
                            ClockButton(title: "Stop", isProminent: true) { Task { await model.stopStopwatch() } }
                        } else {
                            ClockButton(title: "Reset") { Task { await model.resetStopwatch() } }
                                .disabled(watch.isReset)
                                .opacity(watch.isReset ? Motion.pressOpacity : 1)
                            ClockButton(title: watch.isReset ? "Start" : "Resume", isProminent: true) {
                                Task { await model.startStopwatch() }
                            }
                        }
                    }
                    if !watch.laps.isEmpty { laps(watch) }
                }
                .padding(Space.s4)
            }
        }
    }

    private func laps(_ watch: Stopwatch) -> some View {
        let theme = Theme.current
        let fastest = watch.fastestLap
        let slowest = watch.slowestLap
        let shown = Array(watch.laps.enumerated().reversed())
        return GlassGroup {
            LazyVStack(spacing: 0) {
                ForEach(shown, id: \.offset) { index, lap in
                    if index != shown.first?.offset { Divider() }
                    HStack(spacing: Space.s2) {
                        Text("Lap \(index + 1)")
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                        if index == fastest {
                            Text("Fastest").font(Typeface.micro).foregroundStyle(theme.success.color)
                        } else if index == slowest {
                            Text("Slowest").font(Typeface.micro).foregroundStyle(theme.danger.color)
                        }
                        Spacer()
                        Text(ClockMath.duration(lap, hundredths: true))
                            .font(Typeface.tileDetail)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.vertical, Space.s3)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
