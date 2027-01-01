import SwiftUI
import TotalityUI
#if canImport(UIKit)
import UIKit
#endif

/// The front page's cards, top to bottom: alarms, the running timer beside focus, presets, cities, bedtime
/// with the stopwatch, and anything that stops the Clock ringing.
struct ClockOverview: View {
    let model: ClockModel
    let requestedRow: ClockModel.RowRequest?
    let section: ClockModel.Tab?
    let open: (ClockSheet) -> Void
    let openStopwatch: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: Space.s3) {
                    #if DEBUG
                    switch model.sampleBanner {
                    case .offline: OfflineLine()
                    case .failed: FailedRefreshCard { model.sampleBanner = nil }
                    case nil: EmptyView()
                    }
                    #endif
                    TimelineView(.everyMinute) { _ in alarms(at: model.now) }
                        .id(ClockModel.Tab.alarms)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        timers(at: model.isSample ? model.now : context.date)
                    }
                    .id(ClockModel.Tab.timers)
                    presets
                    TimelineView(.everyMinute) { _ in cities(at: model.now) }
                        .id(ClockModel.Tab.world)
                    bedtimeAndStopwatch
                    alerts
                }
                .padding(Space.s4)
            }
            .onChange(of: requestedRow, initial: true) { _, item in
                if let item { scroll.scrollTo(item.row, anchor: .center) }
            }
            .onChange(of: section, initial: true) { _, item in
                if let item, requestedRow == nil { scroll.scrollTo(item, anchor: .top) }
            }
        }
    }

    private var stacks: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Space.s3))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s3))
    }

    // MARK: Alarms

    @ViewBuilder private func alarms(at now: Date) -> some View {
        let alarms = model.alarms
        if alarms.isEmpty {
            EmptyCard("No alarms", systemImage: "alarm") {
                HeaderPill("Add an alarm", isProminent: true) { open(.newAlarm) }
            }
        } else {
            GlassGroup {
                VStack(spacing: 0) {
                    ForEach(alarms) { alarm in
                        if alarm.id != alarms.first?.id { Divider() }
                        alarmRow(alarm, at: now)
                            .id(alarm.id)
                    }
                }
            }
        }
    }

    private func alarmRow(_ alarm: ClockAlarm, at now: Date) -> some View {
        let theme = Theme.current
        let parts = timeParts(hour: alarm.hour, minute: alarm.minute, calendar: model.calendar)
        let name = alarm.label.isEmpty ? model.soundName(alarm.sound) : alarm.label
        return HStack(spacing: Space.s3) {
            Button { open(.alarm(alarm, changedFrom: nil)) } label: {
                stacks {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                        Text(parts.time).font(Typeface.number).monospacedDigit()
                        Text(parts.suffix).font(Typeface.micro)
                    }
                    .foregroundStyle(alarm.isOn ? theme.textPrimary.color : theme.textSecondary.color)
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text(when(alarm, at: now))
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                        Group {
                            Text(repeats(alarm, at: now).map { "\(name) \u{00B7} \($0)" } ?? name)
                            if alarm.fromOtherDevice == true, !alarm.isOn { Text("From another device \u{00B7} off here") }
                            if let source = alarm.source { Text("From \(source.sourceModuleName)") }
                        }
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        if let next = model.nextAlarm, next.alarm.id == alarm.id {
                            Text("Rings \(ClockMath.until(next.date, from: now))")
                                .font(Typeface.tileDetail)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        if let problem = problem(alarm.id, isOn: alarm.isOn) { warning(problem) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            Toggle(isOn: Binding(get: { alarm.isOn }, set: { on in Task { await model.setOn(alarm.id, on) } })) {
                Text(alarm.label.isEmpty ? "Alarm" : alarm.label)
            }
            .toggleStyle(GlassToggleStyle(showsLabel: false))
        }
        .padding(.vertical, Space.s2)
        .selectionWash(requestedRow?.row == alarm.id, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.deleteAlarm(alarm.id) } }
        }
    }

    /// "Tomorrow", "Weekdays" or the date it's for.
    private func when(_ alarm: ClockAlarm, at now: Date) -> String {
        if alarm.date == nil, !alarm.weekdays.isEmpty, alarm.weekdays.count > 1 || !alarm.isOn {
            return ClockMath.repeatText(alarm.weekdays, calendar: model.calendar)
        }
        guard let next = alarm.date ?? ClockMath.nextFire(of: alarm, after: now, in: model.calendar) else { return "Once" }
        if model.calendar.isDate(next, inSameDayAs: now) { return "Today" }
        if let tomorrow = model.calendar.date(byAdding: .day, value: 1, to: now), model.calendar.isDate(next, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        if alarm.date != nil { return next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
        return alarm.weekdays.isEmpty ? "Once" : ClockMath.repeatText(alarm.weekdays, calendar: model.calendar)
    }

    /// The days it repeats on, when the line above says only "Today" or "Tomorrow".
    private func repeats(_ alarm: ClockAlarm, at now: Date) -> String? {
        guard alarm.date == nil, !alarm.weekdays.isEmpty else { return nil }
        let days = ClockMath.repeatText(alarm.weekdays, calendar: model.calendar)
        return when(alarm, at: now) == days ? nil : days
    }

    private func problem(_ id: UUID, isOn: Bool) -> String? {
        if model.failed.contains(id) { return "Not set. iOS didn't take this alarm." }
        return isOn && model.alarmsBlocked && !model.isSample ? "Won\u{2019}t ring" : nil
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(Theme.current.danger.color)
    }

    // MARK: Timers and focus

    private func timers(at now: Date) -> some View {
        var shown = model.activeTimers(at: now)
        if let id = requestedRow?.row, let finished = model.recentlyFinishedTimer(id, at: now) { shown.append(finished) }
        let rest = Array(shown.dropFirst())
        return VStack(spacing: Space.s3) {
            stacks {
                if let first = shown.first { timerCard(first, at: now).id(first.id) }
                FocusCard(model: model)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !rest.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s3, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: Space.s3) {
                    ForEach(rest) { timerCard($0, at: now).id($0.id) }
                }
            }
        }
    }

    private func timerCard(_ timer: RunningTimer, at now: Date) -> some View {
        let theme = Theme.current
        let finished = timer.isFinished(at: now)
        let silent = !model.isSample && (model.failed.contains(timer.id) || model.access == .denied || !model.timersAllowed())
        let name = timer.label.isEmpty ? "Timer" : timer.label
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(name)
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
            Text(ClockMath.duration(timer.remaining(at: now)))
                .font(Typeface.number)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityLabel("Time remaining")
            if !finished {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(timer.endsAt.map { "Ends at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused")
                    Text("of \(ClockMath.length(timer.seconds))")
                }
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
            }
            if finished {
                Text("Finished").font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            } else {
                if silent { warning("Won\u{2019}t ring") }
                HStack(spacing: Space.s2) {
                    HeaderPill(timer.isPaused ? "Resume \(name)" : "Pause \(name)", systemImage: timer.isPaused ? "play.fill" : "pause.fill", iconOnly: true, expands: true, primaryText: true) {
                        Task { timer.isPaused ? await model.resume(timer.id) : await model.pause(timer.id) }
                    }
                    HeaderPill("Cancel \(name)", systemImage: "xmark", iconOnly: true, expands: true, primaryText: true) {
                        Task { await model.cancel(timer.id) }
                    }
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .selectionWash(requestedRow?.row == timer.id, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private var presets: some View {
        let shown = model.items.shownPresets
        return ScrollView(.horizontal) {
            HStack(spacing: Space.s2) {
                ForEach(shown) { preset in
                    HeaderPill("\(preset.name), \(ClockMath.length(preset.seconds))", systemImage: "timer", primaryText: true) {
                        Task { await model.start(preset) }
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "square.and.pencil") { open(.timer(preset)) }
                        Button("Remove", systemImage: "minus.circle", role: .destructive) { Task { await model.removePreset(preset.id) } }
                    }
                }
                PillMenu("Edit", systemImage: "square.and.pencil") {
                    ForEach(shown) { preset in
                        Button("\(preset.name), \(ClockMath.length(preset.seconds))") { open(.timer(preset)) }
                    }
                    Button("New preset", systemImage: "plus") { open(.newPreset) }
                }
                HeaderPill("New timer", systemImage: "plus", primaryText: true) { open(.timer(nil)) }
            }
            .padding(.vertical, Space.s1)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    // MARK: Cities

    @ViewBuilder private func cities(at now: Date) -> some View {
        let theme = Theme.current
        let saved = model.listedCities
        if saved.isEmpty {
            EmptyCard("No cities", systemImage: "globe") {
                HeaderPill("Add a city") { open(.city) }
            }
        } else {
            let zone = model.calendar.timeZone
            let home = saved.first { $0.timeZoneID == zone.identifier }
            let here = timeParts(hour: model.calendar.component(.hour, from: now), minute: model.calendar.component(.minute, from: now), calendar: model.calendar)
            let others = saved.filter { $0.id != home?.id }
            GlassGroup {
                VStack(spacing: 0) {
                    cityRow(home?.name ?? homeName(zone), detail: nil, time: here.time, in: saved, city: home)
                    ForEach(others) { city in
                        let parts = cityTime(city, at: now, calendar: model.calendar)
                        let there = city.timeZone ?? zone
                        Divider()
                        cityRow(
                            city.name,
                            detail: [ClockMath.dayWord(in: there, local: zone, at: now), ClockMath.offsetWords(of: there, from: zone, at: now)]
                                .compactMap { $0 }.joined(separator: " \u{00B7} "),
                            time: parts.suffix.isEmpty ? parts.time : "\(parts.time) \(parts.suffix)", in: saved, city: city
                        )
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
            }
        }
    }

    private func homeName(_ zone: TimeZone) -> String {
        zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone.identifier
    }

    private func cityRow(_ name: String, detail: String?, time: String, in saved: [WorldCity], city: WorldCity?) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(name).font(Typeface.tileRow)
                if let detail {
                    Text(detail).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
            Text(time).font(Typeface.statNumber).monospacedDigit()
        }
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        .selectionWash(city != nil && requestedRow?.row == city?.id, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .accessibilityElement(children: .combine)
        .contextMenu {
            if let city, let index = saved.firstIndex(of: city) {
                if city.timeZoneID != model.calendar.timeZone.identifier, index > 0,
                   saved[index - 1].timeZoneID != model.calendar.timeZone.identifier {
                    Button("Move up", systemImage: "arrow.up") { Task { await model.moveCities(from: [index], to: index - 1) } }
                }
                if city.timeZoneID != model.calendar.timeZone.identifier, index < saved.count - 1 {
                    Button("Move down", systemImage: "arrow.down") { Task { await model.moveCities(from: [index], to: index + 2) } }
                }
                Button("Remove", systemImage: "minus.circle", role: .destructive) { Task { await model.removeCity(city.id) } }
            }
        }
        .draggable(city?.id.uuidString ?? "")
        .dropDestination(for: String.self) { dropped, _ in
            // The home city stays first, so nothing is dropped onto or above it.
            guard let city, city.timeZoneID != model.calendar.timeZone.identifier,
                  let from = saved.firstIndex(where: { $0.id.uuidString == dropped.first }),
                  saved[from].timeZoneID != model.calendar.timeZone.identifier,
                  let to = saved.firstIndex(of: city), from != to else { return false }
            Task { await model.moveCities(from: [from], to: to > from ? to + 1 : to) }
            return true
        }
        .id(city?.id ?? SleepSchedule.wakeID)
    }

    // MARK: Bedtime and stopwatch

    private var bedtimeAndStopwatch: some View {
        let theme = Theme.current
        let sleep = model.device.sleep
        let bed = timeParts(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar)
        let wake = timeParts(hour: sleep.wakeHour, minute: sleep.wakeMinute, calendar: model.calendar)
        let reminder = timeDate(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar)
            .addingTimeInterval(-TimeInterval(sleep.remindMinutes * 60))
        let parts = model.calendar.dateComponents([.hour, .minute], from: reminder)
        let remind = timeParts(hour: parts.hour ?? 0, minute: parts.minute ?? 0, calendar: model.calendar)
        let watch = model.stopwatch
        return GlassGroup {
            VStack(spacing: 0) {
                HStack(spacing: Space.s3) {
                    Button { open(.bedtime) } label: {
                        HStack(spacing: Space.s3) {
                            Image(systemName: "bed.double").foregroundStyle(theme.plum.color).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text("Bed \(bed.time), up \(wake.time)")
                                    .font(Typeface.tileRow)
                                    .foregroundStyle(theme.textPrimary.color)
                                Text("\(ClockMath.length(sleep.sleepMinutes * 60)) \u{00B7} " + (sleep.isOn ? "Reminder at \(remind.time)" : sleep.fromOtherDevice == true ? "From another device \u{00B7} off here" : "Off"))
                                    .font(Typeface.tileDetail)
                                    .foregroundStyle(theme.textSecondary.color)
                                if let problem = problem(SleepSchedule.wakeID, isOn: sleep.isOn) { warning(problem) }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    Toggle("Bedtime and wake-up", isOn: Binding(
                        get: { sleep.isOn },
                        set: { on in
                            var updated = sleep
                            updated.isOn = on
                            Task { await model.save(updated) }
                        }
                    ))
                    .toggleStyle(GlassToggleStyle(showsLabel: false))
                }
                .padding(.vertical, Space.s2)
                Divider()
                Button(action: openStopwatch) {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "stopwatch").foregroundStyle(theme.teal.color).accessibilityHidden(true)
                        Text("Stopwatch").font(Typeface.tileRow).foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        if watch.isRunning {
                            Text("Running").font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                        }
                        Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                    }
                    .frame(minHeight: Metric.headerButton)
                    .padding(.vertical, Space.s1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
            }
        }
    }

    // MARK: What stops it ringing

    @ViewBuilder private var alerts: some View {
        let theme = Theme.current
        let denied = model.access == .denied
        let noAlarms = denied || (!model.alarmsAllowed() && !model.isSample)
        let noTimers = denied || !model.timersAllowed()
        if noAlarms || noTimers {
            let what = noAlarms && noTimers ? "Alarms and timers" : noAlarms ? "Alarms" : "Timers"
            GlassGroup {
                HStack(spacing: Space.s3) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.gold.color).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text(denied || model.isSample ? "Alerts are off for Totality" : "Off in Notifications")
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                        Text("\(what) can\u{2019}t ring")
                            .font(Typeface.tileDetail)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if denied || model.isSample {
                        HeaderPill("Fix", primaryText: true) {
                            #if os(iOS)
                            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            #endif
                        }
                    }
                }
                .padding(.vertical, Space.s2)
            }
        }
        if !model.ringsAsAlarm {
            GlassGroup {
                Text("Alarms and timers need iOS 26 to ring. On \(SystemAlarms.systemName) they come as notifications, which the silent switch mutes and Focus can hold back.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s2)
            }
        }
    }
}
