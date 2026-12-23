import SwiftUI

/// Seven round day buttons across the width it's given, in the person's own week order. 1 is Sunday, as in
/// `Calendar`.
public struct WeekdayPicker: View {
    @Binding var days: Set<Int>
    let calendar: Calendar
    let needsOne: Bool

    /// `needsOne` keeps the last chosen day on, for a rule that means nothing without one.
    public init(days: Binding<Set<Int>>, calendar: Calendar, needsOne: Bool = false) {
        _days = days
        self.calendar = calendar
        self.needsOne = needsOne
    }

    public var body: some View {
        let theme = Theme.current
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        HStack(spacing: 0) {
            ForEach(order, id: \.self) { day in
                let isOn = days.contains(day)
                Button {
                    if !isOn { days.insert(day) } else if !needsOne || days.count > 1 { days.remove(day) }
                } label: {
                    Text(calendar.veryShortWeekdaySymbols[day - 1])
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(isOn ? theme.accentOn.color : theme.textSecondary.color)
                        .fixedIcon()
                        .frame(width: Space.s6 + Space.s1, height: Space.s6 + Space.s1)
                        .background {
                            if isOn { Circle().fill(theme.accent.color) } else { Color.clear.neumorphic(.subtle, in: Circle()) }
                        }
                }
                .buttonStyle(TextPress(gap: 0))
                .accessibilityLabel(calendar.weekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
                if day != order.last { Spacer(minLength: Space.s1 / 2) }
            }
        }
        .frame(maxWidth: Metric.weekdayPickerWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
