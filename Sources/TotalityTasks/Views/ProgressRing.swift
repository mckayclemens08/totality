import SwiftUI
import TotalityUI

/// The ring at the top of Today, centred, with "3 of 7" inside and how each list is going under it.
struct TodayProgressView: View {
    let progress: TodayProgress

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s3) {
                TotalityUI.ProgressRing(progress: fraction, diameter: Space.s7)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(progress.count)
                        .font(Typeface.title)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                        .contentTransition(.numericText())
                    Text("Tasks completed")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if progress.parts.count > 1 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s3) { legend }
                    FlowRow(spacing: Space.s3) { legend }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .motion(Motion.smooth, value: progress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(progress.spoken)
    }

    private var fraction: Double {
        progress.planned == 0 ? 0 : Double(progress.done) / Double(progress.planned)
    }

    @ViewBuilder private var legend: some View {
        let theme = Theme.current
        ForEach(progress.parts) { part in
            HStack(spacing: Space.s1) {
                Text(part.name)
                    .foregroundStyle(theme.textPrimary.color)
                Text("\(part.done) of \(part.planned)")
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .font(Typeface.caption)
        }
    }
}
