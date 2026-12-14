import Charts
import SwiftUI
import TotalityUI

/// Progress (mockup screen 6): weight from Apple Health, kilograms lifted per week, and best lifts.
struct HealthProgressView: View {
    @Bindable var model: HealthModel
    @State private var span = HealthModel.Span.quarter

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let weights = model.weighIns(in: span)
        let volume = model.weeklyVolume()
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack {
                    HealthSectionLabel("Body weight")
                    Spacer()
                    FilterPills(HealthModel.Span.allCases, selection: $span) { $0.rawValue }
                        .fixedSize()
                }
                if let last = weights.last {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                        Text(units.massValue(last.kilograms).formatted())
                            .font(Typeface.number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                        Text(units.mass.symbol).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        Spacer()
                        if let first = weights.first, weights.count > 1 {
                            let change = last.kilograms - first.kilograms
                            Text("\(change < 0 ? "down" : "up") \(units.weight(abs(change))) since \(first.date.formatted(.dateTime.month(.abbreviated).day()))")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    Chart(weights) { weigh in
                        LineMark(x: .value("Day", weigh.date), y: .value("Weight", units.massValue(weigh.kilograms)))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(theme.accent.color)
                        if weights.count < 40 {
                            PointMark(x: .value("Day", weigh.date), y: .value("Weight", units.massValue(weigh.kilograms)))
                                .symbolSize(18)
                                .foregroundStyle(theme.accent.color)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxis {
                        AxisMarks { _ in
                            AxisGridLine().foregroundStyle(theme.highlight.color)
                            AxisValueLabel().foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .chartYAxis {
                        AxisMarks { _ in
                            AxisGridLine().foregroundStyle(theme.highlight.color)
                            AxisValueLabel().foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .frame(height: 160)
                    HealthNote("From Apple Health · \(weights.count) weigh-in\(weights.count == 1 ? "" : "s")")
                } else {
                    HealthNote(model.connected && model.chosen.contains(.bodyWeight)
                        ? "No weigh-ins in Apple Health in this period."
                        : "Let Health read body weight from Apple Health to see the trend here.")
                }
            }
            .itemCard()

            VStack(alignment: .leading, spacing: Space.s3) {
                HealthSectionLabel("Volume by week")
                if volume.allSatisfy({ $0.kilograms == 0 }) {
                    // Bare week numbers in an empty box read as broken (sim walkthrough 2026-12-14).
                    Text("No finished sets in the last few weeks. Finish a workout to see your volume here.")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                Chart(volume, id: \.week) { item in
                    BarMark(x: .value("Week", item.week, unit: .weekOfYear), y: .value(units.mass.symbol, units.massValue(item.kilograms)))
                        .foregroundStyle(theme.accent.color)
                        .cornerRadius(4)
                }
                .chartXAxis {
                    AxisMarks(values: volume.map(\.week)) { _ in
                        AxisValueLabel(format: .dateTime.day(), centered: true)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .chartYAxis {
                    AxisMarks { _ in
                        AxisGridLine().foregroundStyle(theme.highlight.color)
                        AxisValueLabel().foregroundStyle(theme.textSecondary.color)
                    }
                }
                .frame(height: 140)
                }
                HealthNote("\(units.mass.symbol) lifted in finished sets, by the week they started.")
            }
            .itemCard()

            HealthSectionLabel("Personal records")
            if model.bestLifts.isEmpty {
                EmptyCard("No records yet", systemImage: "trophy", detail: "Finish a workout and each lift's best estimated one-rep max shows here.")
            } else {
                GlassGroup {
                    ForEach(Array(model.bestLifts.prefix(8).enumerated()), id: \.element.exerciseID) { index, lift in
                        if index > 0 { Divider().overlay(theme.highlight.color) }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.exerciseName(lift.exerciseID)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                Text("Est. 1RM · \(lift.date.formatted(.dateTime.month(.abbreviated).day()))")
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer()
                            Text(units.weight(lift.estimatedMax)).font(Typeface.headline).monospacedDigit().foregroundStyle(theme.textPrimary.color)
                        }
                        .padding(.vertical, Space.s3)
                    }
                }
            }
        }
    }
}
