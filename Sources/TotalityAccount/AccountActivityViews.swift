import Charts
import SwiftUI
import TotalityCore
import TotalityUI

enum ActivityMetric {
    case reading, music

    var title: String { self == .reading ? "Reading statistics" : "Listening statistics" }
    var detail: String { self == .reading ? "Time in Reader" : "Time listening to music" }
    var firstUse: String {
        self == .reading ? "Time you spend reading will appear here." : "Time you spend listening to music will appear here."
    }
    var module: ModuleID { self == .reading ? .reader : .player }
    var openTitle: String { self == .reading ? "Open Reader" : "Open Music" }
    var icon: String { self == .reading ? "book" : "waveform" }

    func total(_ day: AccountActivity.Day?) -> Double {
        guard let day else { return 0 }
        return self == .reading ? day.reading : day.listening
    }
}

private enum ActivityRange: String, CaseIterable, Identifiable {
    case week = "Week", month = "Month", halfYear = "6 months", year = "Year"

    var id: Self { self }
    var months: Int { self == .halfYear ? 6 : 12 }

    func days(ending today: Date, calendar: Calendar) -> [Date] {
        let start: Date
        switch self {
        case .week: start = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .month: start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        case .halfYear, .year: start = calendar.date(byAdding: .month, value: -months, to: today) ?? today
        }
        let count = (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var bucketDays: Int {
        switch self {
        case .week: 1
        case .month: 3
        case .halfYear: 14
        case .year: 30
        }
    }
}

private struct ActivityBar: Identifiable {
    let date: Date
    let lastDate: Date
    let seconds: Double
    var id: Date { date }
    var spokenDate: String {
        let start = date.formatted(date: .abbreviated, time: .omitted)
        guard date != lastDate else { return start }
        return "\(start) through \(lastDate.formatted(date: .abbreviated, time: .omitted))"
    }
}

@MainActor private func activityBars(_ range: ActivityRange, _ metric: ActivityMetric, _ activity: AccountActivity) -> (bars: [ActivityBar], days: Int) {
    let calendar = Calendar.current
    let dates = range.days(ending: calendar.startOfDay(for: .now), calendar: calendar)
    let bars = stride(from: 0, to: dates.count, by: range.bucketDays).map { index in
        let end = min(index + range.bucketDays, dates.count)
        let total = dates[index..<end].reduce(0.0) { sum, date in
            sum + metric.total(activity.days[AccountActivity.dayKey(date, calendar: calendar)])
        }
        return ActivityBar(date: dates[index], lastDate: dates[end - 1], seconds: total)
    }
    return (bars, dates.count)
}

private func activityDuration(_ seconds: Double) -> String {
    guard seconds >= 60 else { return seconds > 0 ? "<1m" : "0m" }
    let minutes = Int(seconds / 60)
    if minutes < 60 { return "\(minutes)m" }
    return minutes.isMultiple(of: 60) ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
}

struct AccountActivityCard: View {
    let activity: AccountActivity
    let metric: ActivityMetric
    let onOpenActivity: ((ModuleID) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let bars = activityBars(.week, metric, activity).bars
        let total = bars.reduce(0) { $0 + $1.seconds }
        NavigationLink {
            AccountActivityDetail(activity: activity, metric: metric, onOpenActivity: onOpenActivity)
        } label: {
            GlassGroup {
                VStack(alignment: .leading, spacing: Space.s3) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: metric.icon)
                                .font(Typeface.headline)
                                .accessibilityHidden(true)
                        }
                        SectionLabel(metric.title, sentenceCase: true)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(Typeface.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary.color)
                            .accessibilityHidden(true)
                    }
                    HStack(alignment: .bottom, spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(total == 0 ? "No activity yet" : activityDuration(total))
                                .font(total == 0 ? Typeface.callout : Typeface.statNumber)
                                .monospacedDigit()
                            Text("Past 7 days")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: Space.s2)
                        if total > 0, !typeSize.isAccessibilitySize {
                            let maximum = max(1, bars.map(\.seconds).max() ?? 0)
                            HStack(alignment: .bottom, spacing: Space.s1) {
                                ForEach(bars) { bar in
                                    Capsule()
                                        .fill(bar.seconds == 0 ? theme.highlightStrong.color : theme.accent.color)
                                        .frame(width: Space.s2, height: max(Space.s1, Space.s7 * bar.seconds / maximum))
                                }
                            }
                            .accessibilityHidden(true)
                        }
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
                .padding(.vertical, Space.s2)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(SoftPress())
    }
}

/// Round times for a chart's scale, from none to just past `longest`: 10m, 20m, 30m, never 8m, 16m, 25m.
func durationTicks(upTo longest: TimeInterval) -> [TimeInterval] {
    let steps: [TimeInterval] = [15, 30, 60, 120, 300, 600, 900, 1_800, 3_600, 7_200, 14_400, 21_600, 43_200, 86_400]
    var step = steps.first { longest / $0 <= 4 } ?? 86_400
    while longest / step > 4 { step *= 2 }
    return (0...max(1, Int((longest / step).rounded(.up)))).map { TimeInterval($0) * step }
}

private struct AccountActivityDetail: View {
    let activity: AccountActivity
    let metric: ActivityMetric
    let onOpenActivity: ((ModuleID) -> Void)?
    @State private var range = ActivityRange.week
    @State private var showsDailyTotals = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let series = activityBars(range, metric, activity)
        let total = series.bars.reduce(0.0) { $0 + $1.seconds }
        let ticks = durationTicks(upTo: series.bars.map(\.seconds).max() ?? 0)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                Text(metric.detail).font(Typeface.title)
                FilterPills(ActivityRange.allCases, selection: $range) { $0.rawValue }
                    .accessibilityLabel("Time range")

                if total == 0 {
                    Label(metric.firstUse, systemImage: metric.icon)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .itemCard()
                } else {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s3))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s4))
                    layout {
                        StatTile("Daily average", value: activityDuration(total / Double(max(1, series.days))))
                        StatTile("Total", value: activityDuration(total))
                    }
                    Chart(series.bars) { bar in
                        BarMark(
                            x: .value("Date", bar.date, unit: .day),
                            y: .value("Duration", bar.seconds)
                        )
                        .cornerRadius(Space.s1)
                        .foregroundStyle(theme.accent.color)
                        .accessibilityLabel(bar.spokenDate)
                        .accessibilityValue(bar.seconds > 0 && bar.seconds < 60 ? "Less than one minute" : activityDuration(bar.seconds))
                    }
                    .chartYScale(domain: 0...(ticks.last ?? 60))
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: ticks) { tick in
                            AxisGridLine()
                            if let seconds = tick.as(Double.self) {
                                AxisValueLabel {
                                    Text(activityDuration(seconds))
                                        .font(Typeface.micro)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                        }
                    }
                    .frame(height: Space.s8 * 3)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .itemCard()
                    DisclosureGroup("Daily totals", isExpanded: $showsDailyTotals) {
                        if showsDailyTotals { dailyTotals }
                    }
                    .itemCard()
                }
                if let onOpenActivity {
                    HeaderPill(metric.openTitle, systemImage: metric.icon) { onOpenActivity(metric.module) }
                }
                Text("Activity recorded on this device")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: Metric.formWidth)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop())
        .foregroundStyle(theme.textPrimary.color)
        .pushedHeader(metric.title)
    }

    private var dailyTotals: some View {
        let calendar = Calendar.current
        let dates = range.days(ending: calendar.startOfDay(for: .now), calendar: calendar)
        return LazyVStack(alignment: .leading, spacing: Space.s2) {
            ForEach(dates.reversed(), id: \.self) { date in
                let seconds = metric.total(activity.days[AccountActivity.dayKey(date, calendar: calendar)])
                LabeledContent(date.formatted(date: .abbreviated, time: .omitted)) {
                    Text(seconds > 0 && seconds < 60 ? "Less than one minute" : activityDuration(seconds))
                        .monospacedDigit()
                }
                .font(Typeface.callout)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, Space.s2)
    }
}
