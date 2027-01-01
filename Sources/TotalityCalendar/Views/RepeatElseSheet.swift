import SwiftUI
import TotalityCore
import TotalityUI

/// "Something else" under Repeat: every so many days, weeks, months or years, and which days of a week.
struct RepeatElseSheet: View {
    @Binding var draft: EventDraft
    /// The first date's weekday, which is always one of the chosen ones.
    let weekday: Int
    let onClose: () -> Void
    @State private var frequency = RepeatRule.Frequency.weekly
    @State private var interval = 1
    @State private var weekdays: Set<Int> = []

    private var rule: RepeatRule {
        let days = frequency == .weekly ? Array(weekdays.union([weekday])).sorted() : []
        // Only the first date's own day is the plain weekly repeat.
        return RepeatRule(frequency: frequency, spacing: RepeatSpacing(
            interval: interval, weekdays: days == [weekday] ? [] : days, weekStart: draft.spacing.weekStart
        ))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Metric.tileGap) {
                    GlassGroup {
                        Stepper(value: $interval, in: 1...RepeatSpacing.maxInterval) {
                            Text(RepeatRule(frequency: frequency, spacing: RepeatSpacing(interval: interval)).words)
                        }
                        .frame(minHeight: Metric.headerButton)
                        PickerRow("Unit", selection: $frequency) {
                            ForEach(RepeatRule.Frequency.allCases, id: \.self) { Text($0.unit.capitalized + "s").tag($0) }
                        }
                    }
                    if frequency == .weekly {
                        GlassGroup {
                            ForEach(1...7, id: \.self) { day in
                                let chosen = day == weekday || weekdays.contains(day)
                                Button {
                                    if weekdays.remove(day) == nil { weekdays.insert(day) }
                                } label: {
                                    HStack {
                                        Text(Calendar(identifier: .gregorian).weekdaySymbols[day - 1])
                                        Spacer()
                                        if chosen { Image(systemName: "checkmark").accessibilityHidden(true) }
                                    }
                                    .frame(minHeight: Metric.headerButton)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(day == weekday)
                                .accessibilityAddTraits(chosen ? .isSelected : [])
                            }
                        }
                    }
                    HeaderPill("Done", isProminent: true, expands: true) {
                        draft.frequency = rule.frequency
                        draft.spacing = rule.spacing
                        onClose()
                    }
                }
                .font(Typeface.tileRow)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Repeat", onClose: onClose)
        }
        .tint(Theme.current.accent.color)
        .onAppear {
            frequency = draft.frequency ?? .weekly
            interval = draft.spacing.interval
            weekdays = Set(draft.spacing.weekdays)
        }
    }
}
