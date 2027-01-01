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
        let volume = model.weeklyVolume(weeks: 12)
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s3) {
                SideBySide(alignment: .center, spacing: Space.s2) {
                    SectionLabel("Weight")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let last = weights.last {
                        Text(units.wholeWeight(last.kilograms))
                            .font(Typeface.headline)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                    }
                }
                FilterPills(HealthModel.Span.allCases, selection: $span) { $0.rawValue }
                if let last = weights.last {
                    if let first = weights.first, weights.count > 1 {
                        let change = last.kilograms - first.kilograms
                        HealthNote("\(change < 0 ? "down" : "up") \(units.weight(abs(change))) since \(first.date.formatted(.dateTime.month(.abbreviated).day()))")
                    }
                    Chart(weights) { weigh in
                        LineMark(x: .value("Day", weigh.date), y: .value("Weight", units.massValue(weigh.kilograms)))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: Space.s1, lineCap: .round))
                            .foregroundStyle(theme.clay.color)
                        if weights.count < 40 {
                            PointMark(x: .value("Day", weigh.date), y: .value("Weight", units.massValue(weigh.kilograms)))
                                .symbolSize(18)
                                .foregroundStyle(theme.clay.color)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .frame(height: Metric.chart)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    HealthNote("From Apple Health · \(weights.count) weigh-in\(weights.count == 1 ? "" : "s")")
                } else {
                    HealthNote(model.connected && model.chosen.contains(.bodyWeight)
                        ? "No weigh-ins in Apple Health in this period"
                        : "Apple Health isn’t sharing your weight")
                }
            }
            .itemCard()

            VStack(alignment: .leading, spacing: Space.s3) {
                SectionLabel("Lifted each week")
                if volume.allSatisfy({ $0.kilograms == 0 }) {
                    // Bare week numbers in an empty box read as broken (sim walkthrough 2026-12-14).
                    Text("No finished sets in the last few weeks")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                let values = volume.map { units.massValue($0.kilograms) }
                let base = HealthModel.chartBase(values)
                Chart(volume, id: \.week) { item in
                    BarMark(x: .value("Week", item.week, unit: .weekOfYear), yStart: .value("Start", base),
                            yEnd: .value(units.mass.symbol, max(units.massValue(item.kilograms), base)))
                        .foregroundStyle(item.week == volume.last?.week ? theme.teal.color : theme.chip.color)
                        .cornerRadius(Space.s2)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: base...max(values.max() ?? 1, base + 1))
                .frame(height: Metric.chartSmall)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                let floor = base > 0 ? " · Bars start at \(Int(base).formatted()) \(units.mass.symbol)" : ""
                HealthNote("\(units.wholeWeight(volume.last?.kilograms ?? 0)) this week\(floor)")
                }
            }
            .itemCard()

            SectionLabel("Records")
            if model.bestLifts.isEmpty {
                EmptyCard("No records yet", systemImage: "trophy")
            } else {
                GlassGroup {
                    ForEach(Array(model.bestLifts.prefix(8).enumerated()), id: \.element.exerciseID) { index, lift in
                        if index > 0 { Divider().overlay(theme.highlight.color) }
                        HStack(spacing: Space.s2) {
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text(model.exerciseName(lift.exerciseID)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                Text("Est. 1RM · \(lift.date.formatted(.dateTime.month(.abbreviated).day()))")
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer()
                            Text(units.wholeWeight(lift.estimatedMax)).font(Typeface.headline).monospacedDigit().foregroundStyle(theme.textPrimary.color)
                        }
                        .padding(.vertical, Space.s3)
                    }
                }
            }
        }
    }
}
