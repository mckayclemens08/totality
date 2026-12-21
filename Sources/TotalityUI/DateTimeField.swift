import SwiftUI

/// Preserve the caller's allowed range, calendar, locale and label visibility.
public struct DateTimeField: View {
    private let picker: DatePicker<Text>

    public init(_ title: String, selection: Binding<Date>, displayedComponents: DatePickerComponents) {
        picker = DatePicker(title, selection: selection, displayedComponents: displayedComponents)
    }

    public init(_ title: String, selection: Binding<Date>, in range: ClosedRange<Date>, displayedComponents: DatePickerComponents) {
        picker = DatePicker(title, selection: selection, in: range, displayedComponents: displayedComponents)
    }

    public init(_ title: String, selection: Binding<Date>, in range: PartialRangeFrom<Date>, displayedComponents: DatePickerComponents) {
        picker = DatePicker(title, selection: selection, in: range, displayedComponents: displayedComponents)
    }

    public var body: some View { picker }
}

/// Calendar and group events keep their duration when the start moves.
public struct EventTimeFields: View {
    @Binding private var allDay: Bool
    @Binding private var start: Date
    @Binding private var end: Date
    private let onStartChanged: () -> Void

    public init(allDay: Binding<Bool>, start: Binding<Date>, end: Binding<Date>, onStartChanged: @escaping () -> Void = {}) {
        _allDay = allDay
        _start = start
        _end = end
        self.onStartChanged = onStartChanged
    }

    static func shiftedEnd(from old: Date, to new: Date, end: Date) -> Date {
        new.addingTimeInterval(max(0, end.timeIntervalSince(old)))
    }

    public var body: some View {
        let parts: DatePickerComponents = allDay ? [.date] : [.date, .hourAndMinute]
        Group {
            Toggle("All day", isOn: $allDay)
            DateTimeField("Starts", selection: $start, displayedComponents: parts)
                .onChange(of: start) { old, new in
                    end = Self.shiftedEnd(from: old, to: new, end: end)
                    onStartChanged()
                }
            DateTimeField("Ends", selection: $end, displayedComponents: parts)
        }
    }
}
