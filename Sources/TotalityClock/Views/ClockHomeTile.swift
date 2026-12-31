import SwiftUI
import TotalityUI

/// Encrypted on-device snapshot copy of Clock's medium Home card (HOME-17 / Closing 43).
public struct ClockHomeCopy: Codable, Equatable, Sendable {
    public let value: String
    public let primaryLabel: String?
    public let secondaryLabel: String?
    public let targetTab: String?
    public let targetRow: String?
    public let timerEndDate: Date?
    public let timerLabel: String?

    public init(
        value: String,
        primaryLabel: String?,
        secondaryLabel: String?,
        targetTab: String? = nil,
        targetRow: String? = nil,
        timerEndDate: Date? = nil,
        timerLabel: String? = nil
    ) {
        self.value = value
        self.primaryLabel = primaryLabel
        self.secondaryLabel = secondaryLabel
        self.targetTab = targetTab
        self.targetRow = targetRow
        self.timerEndDate = timerEndDate
        self.timerLabel = timerLabel
    }
}

/// Shared medium Clock card used by both live `ClockHomeTile` (when idle) and saved `SavedClockHomeTile`.
struct ClockMediumCard: View {
    let value: String
    let primaryLabel: String?
    let secondaryLabel: String?
    let valueLabel: String
    let onTapValue: (() -> Void)?
    let onTapPrimary: (() -> Void)?
    let onTapSecondary: (() -> Void)?

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: 6) {
            TileHeader("Clock", systemImage: "alarm")
            HStack(alignment: .center, spacing: Space.s2) {
                let valueView = Text(value)
                    .font(.custom("Geist", size: 52, relativeTo: .largeTitle).weight(.light))
                    .tracking(-1.5)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let onTapValue {
                    valueView.tileLink(valueLabel, action: onTapValue)
                } else {
                    valueView
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if let primaryLabel {
                        let primary = Text(primaryLabel)
                            .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        if let onTapPrimary {
                            primary.tileLink(primaryLabel, action: onTapPrimary)
                        } else {
                            primary
                        }
                    }
                    if let secondaryLabel {
                        let secondary = Text(secondaryLabel)
                            .font(.custom("Geist", size: 14, relativeTo: .footnote))
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                        if let onTapSecondary {
                            secondary.tileLink(secondaryLabel, action: onTapSecondary)
                        } else {
                            secondary
                        }
                    }
                }
            }
            .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: 0)
        }
    }
}

/// Saved Clock Home tile rendering a live countdown for saved running timers or the idle alarm/city card.
/// Always opens Clock itself on tap until the live model arrives (never the wrong item, Closing 43).
public struct SavedClockHomeTile: View {
    private let copy: ClockHomeCopy
    private let onOpen: @MainActor () -> Void

    public init(copy: ClockHomeCopy, onOpen: @escaping @MainActor () -> Void = {}) {
        self.copy = copy
        self.onOpen = onOpen
    }

    public var body: some View {
        Group {
            if let endDate = copy.timerEndDate {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, endDate.timeIntervalSince(context.date))
                    ClockMediumCard(
                        value: ClockMath.duration(remaining),
                        primaryLabel: copy.timerLabel.flatMap { $0.isEmpty ? nil : $0 } ?? "Timer",
                        secondaryLabel: remaining > 0 ? nil : "Done",
                        valueLabel: "Clock",
                        onTapValue: nil,
                        onTapPrimary: nil,
                        onTapSecondary: nil
                    )
                }
            } else {
                ClockMediumCard(
                    value: copy.value,
                    primaryLabel: copy.primaryLabel,
                    secondaryLabel: copy.secondaryLabel,
                    valueLabel: "Clock",
                    onTapValue: nil,
                    onTapPrimary: nil,
                    onTapSecondary: nil
                )
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .tilePadding()
    }
}

extension ClockModel {
    public var homeCopy: ClockHomeCopy? {
        guard phase == .ready else { return nil }
        let date = now
        if let timer = homeTimer, !timer.isPaused {
            let endDate = date.addingTimeInterval(max(0, timer.remaining(at: date)))
            return ClockHomeCopy(
                value: ClockMath.duration(timer.remaining(at: date)),
                primaryLabel: timer.label.isEmpty ? "Timer" : timer.label,
                secondaryLabel: nil,
                targetTab: nil,
                targetRow: nil,
                timerEndDate: endDate,
                timerLabel: timer.label
            )
        }
        let next = nextAlarm
        let value = next.map { HomeTime.compact($0.date, in: calendar) } ?? HomeTime.compact(date, in: calendar)
        let primaryLabel = next.map { ClockHomeTile.alarmLabel($0.date, from: date, calendar: calendar) }
        let secondaryLabel = items.shownCities.first.map { city in
            let parts = cityTime(city, at: date, calendar: calendar)
            return "\(city.name) \(parts.time) \(parts.suffix)"
        }
        return ClockHomeCopy(
            value: value,
            primaryLabel: primaryLabel,
            secondaryLabel: secondaryLabel,
            targetTab: nil,
            targetRow: nil,
            timerEndDate: nil,
            timerLabel: nil
        )
    }
}

/// The Clock's home tile (issue 204, section 6). Small is a glance: the next alarm, or a running timer.
/// Medium shows the next alarm and one timer action. Large is a workspace: running timers and the stopwatch
/// with Pause and Lap, and presets that start a timer from Home.
public struct ClockHomeTile: View {
    private let model: ClockModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    public init(model: ClockModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        // Seconds only while something is counting them. An alarm and a city's time change on the minute.
        if isCounting {
            TimelineView(.periodic(from: .now, by: 1)) { context in tile(context.date) }
        } else {
            TimelineView(.everyMinute) { _ in tile(model.now) }
        }
    }

    private var isCounting: Bool {
        switch size {
        case .small: model.timers.contains { !$0.isPaused }
        case .medium: model.homeTimer?.isPaused == false
        case .large: model.timers.contains { !$0.isPaused } || model.stopwatch.isRunning
        }
    }

    private func tile(_ now: Date) -> some View {
        Group {
            switch size {
            case .small: small(now)
            case .medium: home(now)
            case .large: large(now)
            }
        }
        .tilePadding()
    }

    func open(_ tab: ClockModel.Tab, row: UUID? = nil) {
        model.clearRequestedDestination()
        if tab == .alarms, row == SleepSchedule.wakeID {
            // Wake-up belongs to the sleep schedule and has no ordinary alarm row.
            model.requestedTab = .alarms
            model.requestRow("bedtime:\(SleepSchedule.wakeID)")
        } else if let row {
            model.request(tab: tab, row: row)
        } else {
            model.requestedTab = tab
        }
        onOpen()
    }

    // MARK: Small

    private func small(_ now: Date) -> some View {
        let theme = Theme.current
        let timer = model.timers.filter { !$0.isPaused }.min { $0.remaining(at: now) < $1.remaining(at: now) }
        return VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader("Clock", systemImage: "alarm")
            Spacer(minLength: 0)
            if let timer {
                Text(ClockMath.duration(timer.remaining(at: now)))
                    .font(Typeface.title.weight(.bold)).monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                Text(timer.label.isEmpty ? "Timer" : timer.label)
                    .font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color).lineLimit(1)
            } else if let next = model.nextAlarm {
                let parts = timeParts(hour: next.alarm.hour, minute: next.alarm.minute, calendar: model.calendar)
                HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                    Text(parts.time).font(Typeface.title.weight(.bold)).monospacedDigit()
                    Text(parts.suffix).font(Typeface.tileDetail)
                }
                .foregroundStyle(theme.textPrimary.color)
                Text(ClockMath.until(next.date, from: now))
                    .font(Typeface.tileDetail.weight(.semibold)).foregroundStyle(theme.accent.color)
            } else {
                Text(model.blockedNote ?? "No alarms yet").font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    static func alarmLabel(_ date: Date, from now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
        ).day ?? 0
        if days == 1 { return "Alarm tomorrow" }
        if days > 1 { return "Alarm in \(days) days" }
        if date.timeIntervalSince(now) > 24 * 60 * 60 - 60 { return "Alarm today" }
        return "Alarm \(ClockMath.until(date, from: now))"
    }

    func alarmLabel(_ date: Date, from now: Date) -> String {
        Self.alarmLabel(date, from: now, calendar: model.calendar)
    }

    @ViewBuilder
    private func home(_ now: Date) -> some View {
        let theme = Theme.current
        if let timer = model.homeTimer {
            VStack(alignment: .leading, spacing: 6) {
                TileHeader("Clock", systemImage: "alarm")
                HStack(alignment: .center, spacing: Space.s2) {
                    Text(ClockMath.duration(timer.remaining(at: now)))
                        .font(.custom("Geist", size: 52, relativeTo: .largeTitle).weight(.light))
                        .tracking(-1.5)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .tileLink(timer.label.isEmpty ? "Timer" : timer.label) {
                            open(.timers, row: timer.id)
                        }
                    Spacer(minLength: 0)
                    TileButton(timer.isPaused ? "Resume" : "Pause", systemImage: timer.isPaused ? "play.fill" : "pause.fill") {
                        Task { timer.isPaused ? await model.resume(timer.id) : await model.pause(timer.id) }
                    }
                    .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                    .tileControl()
                }
                .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
            }
        } else if let city = model.items.shownCities.first {
            let next = model.nextAlarm
            let parts = cityTime(city, at: now, calendar: model.calendar)
            ClockMediumCard(
                value: next.map { HomeTime.compact($0.date, in: model.calendar) } ?? HomeTime.compact(now, in: model.calendar),
                primaryLabel: next.map { alarmLabel($0.date, from: now) } ?? model.blockedNote,
                secondaryLabel: "\(city.name) \(parts.time) \(parts.suffix)",
                valueLabel: next.map { "Next alarm \($0.alarm.label)" } ?? "Alarms",
                onTapValue: { open(.alarms, row: next?.alarm.id) },
                onTapPrimary: { open(.alarms, row: next?.alarm.id) },
                onTapSecondary: { open(.world, row: city.id) }
            )
        } else {
            let next = model.nextAlarm
            VStack(alignment: .leading, spacing: 6) {
                TileHeader("Clock", systemImage: "alarm")
                HStack(alignment: .center, spacing: Space.s2) {
                    Text(next.map { HomeTime.compact($0.date, in: model.calendar) } ?? HomeTime.compact(now, in: model.calendar))
                        .font(.custom("Geist", size: 52, relativeTo: .largeTitle).weight(.light))
                        .tracking(-1.5)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .tileLink(next.map { "Next alarm \($0.alarm.label)" } ?? "Alarms") {
                            open(.alarms, row: next?.alarm.id)
                        }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        if let note = model.blockedNote {
                            Text(note)
                                .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                                .foregroundStyle(theme.danger.color)
                                .lineLimit(1)
                        }
                        if let next {
                            let label = alarmLabel(next.date, from: now)
                            Text(label)
                                .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .tileLink(label) {
                                    open(.alarms, row: next.alarm.id)
                                }
                        }
                        if let preset = model.homePreset {
                            TileButton("Start \(ClockMath.length(preset.seconds))", systemImage: "play.fill") {
                                Task { await model.startHomePreset(preset) }
                            }
                            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                            .tileControl()
                        }
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Medium

    private func medium(_ now: Date) -> some View {
        let theme = Theme.current
        let cities = Array(model.items.shownCities.prefix(4))
        return VStack(alignment: .leading, spacing: Space.s3) {
            TileHeader("World clock", systemImage: "globe")
            if cities.isEmpty {
                Text("No cities yet")
                    .font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            }
            TileList(cities) { city in
                let parts = cityTime(city, at: now, calendar: model.calendar)
                HStack(spacing: Space.s2) {
                    Text(city.name).font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color).lineLimit(1)
                    Spacer(minLength: Space.s2)
                    Text("\(parts.time) \(parts.suffix)").font(Typeface.tileRow.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                }
                .tileLink(city.name) { open(.world) }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Large

    private func large(_ now: Date) -> some View {
        let theme = Theme.current
        let watch = model.stopwatch
        return VStack(alignment: .leading, spacing: Space.s3) {
            TileHeader("Clock", systemImage: "timer")
            ForEach(model.timers.prefix(2)) { timer in
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(timer.label.isEmpty ? "Timer" : timer.label).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                        Text(ClockMath.duration(timer.remaining(at: now))).font(Typeface.title).monospacedDigit().foregroundStyle(theme.textPrimary.color)
                    }
                    Spacer(minLength: 0)
                    TileButton(timer.isPaused ? "Resume" : "Pause", systemImage: timer.isPaused ? "play.fill" : "pause.fill") {
                        Task { timer.isPaused ? await model.resume(timer.id) : await model.pause(timer.id) }
                    }
                    .tileControl()
                }
            }
            HStack(spacing: Space.s2) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Stopwatch").font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                    Text(ClockMath.duration(watch.elapsed(at: now), hundredths: true)).font(Typeface.title).monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                }
                Spacer(minLength: 0)
                if watch.isRunning {
                    TileButton("Lap", systemImage: "flag") { Task { await model.lap() } }.tileControl()
                    TileButton("Stop", systemImage: "pause.fill") { Task { await model.stopStopwatch() } }.tileControl()
                } else {
                    TileButton(watch.isReset ? "Start" : "Resume", systemImage: "play.fill", isProminent: true) { Task { await model.startStopwatch() } }.tileControl()
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: Space.s2) {
                ForEach(model.items.shownPresets.prefix(3)) { preset in
                    TileButton("\(preset.name) \(ClockMath.length(preset.seconds))", systemImage: "play.fill") {
                        Task { await model.start(preset) }
                    }
                    .tileControl()
                }
            }
        }
    }
}
