import SwiftUI

/// Every date and time in Totality is chosen here (approved mockup F8, B14): a row with the value, which opens a
/// glass sheet with a month, a time, or both. Keeps the caller's range, calendar, time zone and locale.
public struct DateTimeField: View {
    public enum Look: Sendable {
        /// The value in a row, opening the sheet.
        case row
        /// The month itself, in place.
        case month
        /// The time wheel itself, in place.
        case wheel
    }

    private let title: String
    @Binding private var selection: Date
    private let range: ClosedRange<Date>
    private let parts: DatePickerComponents
    private var look = Look.row
    private var showsLabel = true
    private var showsYear = true
    @State private var choosing = false
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(_ title: String, selection: Binding<Date>, displayedComponents: DatePickerComponents) {
        self.init(title, selection: selection, in: Date.distantPast...Date.distantFuture, displayedComponents: displayedComponents)
    }

    public init(_ title: String, selection: Binding<Date>, in range: PartialRangeFrom<Date>, displayedComponents: DatePickerComponents) {
        self.init(title, selection: selection, in: range.lowerBound...max(range.lowerBound, Date.distantFuture), displayedComponents: displayedComponents)
    }

    public init(_ title: String, selection: Binding<Date>, in range: ClosedRange<Date>, displayedComponents: DatePickerComponents) {
        self.title = title
        _selection = selection
        self.range = range
        parts = displayedComponents
    }

    /// The month or the wheel shown in place rather than in a sheet.
    public func look(_ look: Look) -> DateTimeField {
        var copy = self
        copy.look = look
        return copy
    }

    /// Only the value, for a row that already says what it is. VoiceOver still reads the title.
    public func hidingLabel() -> DateTimeField {
        var copy = self
        copy.showsLabel = false
        return copy
    }

    /// A day that comes round every year, such as a birthday whose year isn't known.
    public func showingYear(_ shows: Bool) -> DateTimeField {
        var copy = self
        copy.showsYear = shows
        return copy
    }

    private var chosenCalendar: Calendar {
        var chosen = calendar
        chosen.timeZone = timeZone
        chosen.locale = locale
        return chosen
    }

    public var body: some View {
        switch look {
        case .month:
            MonthPicker(selection: $selection, range: range, calendar: chosenCalendar, showsYear: showsYear)
        case .wheel:
            TimeWheel(title: title, selection: $selection, range: range)
        case .row:
            row
        }
    }

    private var row: some View {
        let theme = Theme.current
        let value = DateFieldText.value(selection, parts: parts, calendar: chosenCalendar, showsYear: showsYear)
        let isStacked = showsLabel && typeSize.isAccessibilitySize
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
            : AnyLayout(HStackLayout(spacing: Space.s2))
        return Button { choosing = true } label: {
            layout {
                if showsLabel {
                    Text(title)
                    if !isStacked { Spacer(minLength: Space.s2) }
                }
                Text(value)
                    .monospacedDigit()
                    .multilineTextAlignment(isStacked ? .leading : .trailing)
                    .foregroundStyle((showsLabel ? theme.textSecondary : theme.textPrimary).color)
            }
            .frame(maxWidth: isStacked ? .infinity : nil, minHeight: Metric.headerButton, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAddTraits(.isButton)
        .sheet(isPresented: $choosing) {
            DateTimeSheet(title: title, start: selection, range: range, parts: parts, calendar: chosenCalendar, showsYear: showsYear) { selection = $0 }
        }
    }
}

enum DateFieldText {
    /// "Sat, Dec 26 · 7:30 AM". The year shows only when it isn't this one.
    static func value(_ date: Date, parts: DatePickerComponents, calendar: Calendar, showsYear: Bool = true, now: Date = Date()) -> String {
        guard showsYear else {
            return date.formatted(Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone).month(.wide).day())
        }
        var day = Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { day = day.year() }
        let time = Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
            .hour().minute()
        let shown = [parts.contains(.date) ? date.formatted(day) : nil, parts.contains(.hourAndMinute) ? date.formatted(time) : nil]
        return shown.compactMap { $0 }.joined(separator: " · ")
    }
}

/// One month as rows of seven, starting on the calendar's own first weekday.
public struct MonthGrid: Equatable {
    public let first: Date
    /// Nil where a week starts before the month or runs past it.
    public let days: [Date?]

    /// `aligned` puts each day under its weekday. A day with no year has none.
    public init(containing date: Date, calendar: Calendar, aligned: Bool = true) {
        let month = calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 0)
        first = month.start
        let lead = aligned ? (calendar.component(.weekday, from: month.start) - calendar.firstWeekday + 7) % 7 : 0
        let count = calendar.range(of: .day, in: .month, for: month.start)?.count ?? 0
        var cells: [Date?] = Array(repeating: nil, count: lead)
        cells += (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month.start) }
        while !cells.count.isMultiple(of: 7) { cells.append(nil) }
        days = cells
    }

    public static func weekdays(_ calendar: Calendar) -> [String] {
        let names = calendar.veryShortStandaloneWeekdaySymbols
        let shift = calendar.firstWeekday - 1
        return Array(names[shift...] + names[..<shift])
    }

    /// `day` with the time of day `date` has, kept inside `range`.
    static func moving(_ date: Date, to day: Date, in range: ClosedRange<Date>, calendar: Calendar) -> Date {
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        let moved = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: day) ?? day
        return min(max(moved, range.lowerBound), range.upperBound)
    }

    /// The months of the year that starts at `year`, by their first day.
    static func months(ofYear year: Date, calendar: Calendar) -> [Date] {
        // Some calendars count a leap month in every year, so the year's own end decides.
        let end = calendar.dateInterval(of: .year, for: year)?.end ?? .distantFuture
        return (0..<14).compactMap { calendar.date(byAdding: .month, value: $0, to: year) }.filter { $0 < end }
    }

    /// The same month in another year, by its first day. A leap month that year doesn't have gives the one it goes by there.
    static func month(like month: Date, inYear year: Date, calendar: Calendar) -> Date? {
        let wanted = calendar.dateComponents([.month], from: month)
        let others = months(ofYear: year, calendar: calendar).map { ($0, calendar.dateComponents([.month], from: $0)) }
        return (others.first { $0.1.month == wanted.month && $0.1.isLeapMonth == wanted.isLeapMonth }
            ?? others.first { ($0.1.month ?? 0) >= (wanted.month ?? 0) } ?? others.last)?.0
    }

    /// The years on offer, by their first day: about a lifetime back and fifty years on, and always the one shown.
    static func years(around date: Date, in range: ClosedRange<Date>, calendar: Calendar, now: Date = Date()) -> [Date] {
        guard let current = calendar.dateInterval(of: .year, for: now)?.start,
              let shown = calendar.dateInterval(of: .year, for: date)?.start else { return [] }
        var years = (-125...50).compactMap { calendar.date(byAdding: .year, value: $0, to: current) }.filter { year in
            let end = calendar.dateInterval(of: .year, for: year)?.end ?? year
            return year <= range.upperBound && end > range.lowerBound
        }
        if !years.contains(shown) { years = (years + [shown]).sorted() }
        return years
    }

    /// `date` moved to another month, on the same day or that month's last.
    static func moving(_ date: Date, toMonth month: Date, in range: ClosedRange<Date>, calendar: Calendar) -> Date {
        let last = calendar.range(of: .day, in: .month, for: month)?.count ?? 28
        let day = min(calendar.component(.day, from: date), last)
        return moving(date, to: calendar.date(byAdding: .day, value: day - 1, to: month) ?? month, in: range, calendar: calendar)
    }

    /// Whether any moment of `day` is inside `range`.
    static func allows(_ day: Date, in range: ClosedRange<Date>, calendar: Calendar) -> Bool {
        let start = calendar.startOfDay(for: day)
        let next = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return start <= range.upperBound && next > range.lowerBound
    }
}

struct MonthPicker: View {
    @Binding var selection: Date
    let range: ClosedRange<Date>
    let calendar: Calendar
    let showsYear: Bool
    @State private var shown: Date
    @State private var choosingMonth = false
    /// The most weeks shown so far. A shorter month keeps that room, so the buttons below stay where they are.
    @State private var weeks: Int

    init(selection: Binding<Date>, range: ClosedRange<Date>, calendar: Calendar, showsYear: Bool = true) {
        self.showsYear = showsYear
        _selection = selection
        self.range = range
        self.calendar = calendar
        _shown = State(initialValue: selection.wrappedValue)
        _weeks = State(initialValue: MonthGrid(containing: selection.wrappedValue, calendar: calendar, aligned: showsYear).days.count / 7)
    }

    var body: some View {
        let theme = Theme.current
        let grid = MonthGrid(containing: shown, calendar: calendar, aligned: showsYear)
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s1) {
                // A birthday can be hundreds of months back, so the title opens the months and years themselves.
                Button { withMotion(Motion.smooth) { choosingMonth.toggle() } } label: {
                    HStack(spacing: Space.s1) {
                        Text(monthName(grid.first)).font(Typeface.headline)
                        Image(systemName: "chevron.down")
                            .font(Typeface.caption.weight(.semibold))
                            .rotationEffect(.degrees(choosingMonth ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(monthName(grid.first))
                .accessibilityHint(choosingMonth ? "Shows the days" : showsYear ? "Chooses another month or year" : "Chooses another month")
                Spacer(minLength: Space.s2)
                if !choosingMonth {
                    step(-1, "Previous month", "chevron.left", from: grid)
                    step(1, "Next month", "chevron.right", from: grid)
                }
            }
            ZStack {
                days(grid)
                    .frame(minHeight: CGFloat(max(weeks, grid.days.count / 7)) * Metric.headerButton + (showsYear ? Space.s5 : 0), alignment: .top)
                    .opacity(choosingMonth ? 0 : 1).allowsHitTesting(!choosingMonth).accessibilityHidden(choosingMonth)
                if choosingMonth { wheels(grid) }
            }
        }
        // Seven numbers to a row only fit up to here.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onChange(of: selection) { _, new in
            if !calendar.isDate(new, equalTo: shown, toGranularity: .month) { shown = new }
        }
        .onChange(of: grid.days.count) { _, new in weeks = max(weeks, new / 7) }
    }

    /// The month and the year, side by side. Turning them moves the chosen day too, so Set date keeps what's on screen.
    private func wheels(_ grid: MonthGrid) -> some View {
        let year = calendar.dateInterval(of: .year, for: grid.first)?.start ?? grid.first
        let months = MonthGrid.months(ofYear: year, calendar: calendar)
        let index = months.firstIndex(of: grid.first) ?? 0
        func go(to month: Date) {
            let moved = MonthGrid.moving(selection, toMonth: month, in: range, calendar: calendar)
            selection = moved
            shown = moved
        }
        return HStack(spacing: 0) {
            Picker("Month", selection: Binding(get: { index }, set: { go(to: months[min($0, months.count - 1)]) })) {
                ForEach(Array(months.enumerated()), id: \.offset) { offset, month in Text(name(month) { $0.month(.wide) }).tag(offset) }
            }
            if showsYear {
                Picker("Year", selection: Binding(get: { year }, set: { new in
                    if let month = MonthGrid.month(like: grid.first, inYear: new, calendar: calendar) { go(to: month) }
                })) {
                    ForEach(MonthGrid.years(around: shown, in: range, calendar: calendar), id: \.self) { Text(name($0) { $0.year() }).tag($0) }
                }
            }
        }
        #if os(iOS)
        .pickerStyle(.wheel)
        #endif
        .labelsHidden()
    }

    private func days(_ grid: MonthGrid) -> some View {
        let theme = Theme.current
        return Group {
            // Plain rows of seven: a lazy grid misjudged its height, and the last week fell out of the card.
            VStack(spacing: 0) {
                if showsYear {
                    HStack(spacing: 0) {
                        ForEach(Array(MonthGrid.weekdays(calendar).enumerated()), id: \.offset) { _, name in
                            Text(name)
                                .font(Typeface.micro)
                                .foregroundStyle(theme.textSecondary.color)
                                .frame(maxWidth: .infinity, minHeight: Space.s5)
                                .accessibilityHidden(true)
                        }
                    }
                }
                ForEach(Array(stride(from: 0, to: grid.days.count, by: 7)), id: \.self) { start in
                    HStack(spacing: 0) {
                        ForEach(start..<min(start + 7, grid.days.count), id: \.self) { index in
                            if let day = grid.days[index] {
                                cell(day)
                            } else {
                                Color.clear.frame(height: Metric.headerButton).accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func cell(_ day: Date) -> some View {
        let theme = Theme.current
        let chosen = calendar.isDate(day, inSameDayAs: selection)
        let allowed = MonthGrid.allows(day, in: range, calendar: calendar)
        let today = calendar.isDateInToday(day)
        return Button { selection = MonthGrid.moving(selection, to: day, in: range, calendar: calendar) } label: {
            Text("\(calendar.component(.day, from: day))")
                .font(chosen || today ? Typeface.callout.weight(.semibold) : Typeface.callout)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle((chosen ? theme.accentOn : theme.textPrimary).color.opacity(allowed ? 1 : 0.35))
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .background { if chosen { Circle().fill(theme.accent.color).padding(Space.hairline) } }
                .overlay(alignment: .bottom) {
                    if today, !chosen {
                        Circle().fill(theme.textPrimary.color).frame(width: Space.s1, height: Space.s1).padding(.bottom, Space.s1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .disabled(!allowed)
        .accessibilityLabel(name(day) { showsYear ? $0.weekday(.wide).month(.wide).day().year() : $0.month(.wide).day() })
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func step(_ months: Int, _ label: String, _ symbol: String, from grid: MonthGrid) -> some View {
        var target = calendar.date(byAdding: .month, value: months, to: grid.first) ?? grid.first
        // With no year, January is what comes after December, in the same one.
        if !showsYear, !calendar.isDate(target, equalTo: grid.first, toGranularity: .year) {
            target = calendar.date(byAdding: .year, value: -months.signum(), to: target) ?? target
        }
        let month = calendar.dateInterval(of: .month, for: target)
        let allowed = month.map { $0.start <= range.upperBound && $0.end > range.lowerBound } ?? false
        return HeaderButton(label, systemImage: symbol) { withMotion(Motion.smooth) { shown = target } }.disabled(!allowed).opacity(allowed ? 1 : 0.35)
    }

    private func monthName(_ date: Date) -> String {
        name(date) { showsYear ? $0.month(.wide).year() : $0.month(.wide) }
    }

    private func name(_ date: Date, _ style: (Date.FormatStyle) -> Date.FormatStyle) -> String {
        date.formatted(style(Date.FormatStyle(locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)))
    }
}

struct TimeWheel: View {
    let title: String
    @Binding var selection: Date
    let range: ClosedRange<Date>

    var body: some View {
        DatePicker(title, selection: $selection, in: range, displayedComponents: .hourAndMinute)
            #if os(iOS)
            .datePickerStyle(.wheel)
            #endif
            .labelsHidden()
            .frame(maxWidth: .infinity)
    }
}

/// The month and the time share one place: the time at the top swaps between them.
struct DateTimeSheet: View {
    let title: String
    let range: ClosedRange<Date>
    let parts: DatePickerComponents
    let calendar: Calendar
    let showsYear: Bool
    let onSet: (Date) -> Void
    @State private var draft: Date
    @State private var showingTime: Bool
    @State private var height: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    init(title: String, start: Date, range: ClosedRange<Date>, parts: DatePickerComponents, calendar: Calendar, showsYear: Bool = true, onSet: @escaping (Date) -> Void) {
        self.showsYear = showsYear
        self.title = title
        self.range = range
        self.parts = parts
        self.calendar = calendar
        self.onSet = onSet
        _draft = State(initialValue: min(max(start, range.lowerBound), range.upperBound))
        _showingTime = State(initialValue: !parts.contains(.date))
    }

    private var hasBoth: Bool { parts.contains(.date) && parts.contains(.hourAndMinute) }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(title)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                if hasBoth {
                    FilterPills([false, true], selection: $showingTime, title: { time in
                        DateFieldText.value(draft, parts: time ? .hourAndMinute : .date, calendar: calendar)
                    })
                }
                if showingTime {
                    TimeWheel(title: title, selection: $draft, range: range)
                } else {
                    MonthPicker(selection: $draft, range: range, calendar: calendar, showsYear: showsYear)
                }
                HStack(spacing: Space.s3) {
                    HeaderPill("Cancel", expands: true) { dismiss() }
                    HeaderPill(parts.contains(.hourAndMinute) ? "Set time" : "Set date", isProminent: true, expands: true) {
                        onSet(min(max(draft, range.lowerBound), range.upperBound))
                        dismiss()
                    }
                }
            }
            .padding(Space.s4)
            .padding(.top, Space.s3)
            .background(GeometryReader { proxy in
                Color.clear.onAppear { height = max(height, proxy.size.height) }
                    .onChange(of: proxy.size.height) { _, new in height = max(height, new) }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .background(Backdrop().ignoresSafeArea())
        // As tall as what's inside, so nothing is cut off at any text size and there's no empty space below.
        .presentationDetents(height > 0 ? [.height(height)] : [.medium])
        .presentationDragIndicator(.visible)
    }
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
            Toggle("All day", isOn: $allDay).frame(minHeight: Metric.headerButton)
            DateTimeField("Starts", selection: $start, displayedComponents: parts)
                .onChange(of: start) { old, new in
                    end = Self.shiftedEnd(from: old, to: new, end: end)
                    onStartChanged()
                }
            DateTimeField("Ends", selection: $end, displayedComponents: parts)
        }
    }
}
