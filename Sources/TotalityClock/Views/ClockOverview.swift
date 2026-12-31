import SwiftUI
import TotalityUI

struct ClockOverview: View {
    let model: ClockModel
    let onOpen: (ClockModel.Tab) -> Void
    @State private var editingBedtime = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s3) {
                FocusCard(model: model)
                TimelineView(.everyMinute) { _ in
                    let now = model.now
                    VStack(spacing: Space.s3) {
                        let layout = dynamicTypeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: Space.s3))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s3))
                        // Side by side, the two cards share the taller one's height.
                        layout {
                            alarmCard(at: now)
                            bedtimeCard
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        worldCard(at: now)
                        stats(at: now)
                    }
                }
                HeaderPill("Timers and stopwatch", systemImage: "timer") { onOpen(.timers) }
            }
            .padding(Space.s4)
        }
        .sheet(isPresented: $editingBedtime) {
            BedtimeSheet(model: model, sleep: model.device.sleep) { editingBedtime = false }
        }
    }

    private func alarmCard(at now: Date) -> some View {
        let next = ClockMath.nextAlarm(
            in: model.alarms.filter { !model.failed.contains($0.id) }, after: now, in: model.calendar
        )
        let alarm = next?.alarm ?? model.alarms.first
        let time = alarm.map { timeParts(hour: $0.hour, minute: $0.minute, calendar: model.calendar) }
        let detail: String
        if model.alarmsBlocked, alarm?.isOn == true {
            detail = "Won\u{2019}t ring"
        } else if let next {
            detail = "\(ClockMath.repeatText(next.alarm.weekdays, calendar: model.calendar)) · \(ClockMath.until(next.date, from: now))"
        } else if let alarm {
            detail = model.failed.contains(alarm.id) ? "Couldn't set this alarm" : alarm.isOn ? "No upcoming alarm" : "Alarm is off"
        } else {
            detail = "Add an alarm"
        }
        return scheduleCard("Alarm", time: time, detail: detail, open: { onOpen(.alarms) }) {
            if let alarm {
                Toggle("Alarm", isOn: Binding(
                    get: { alarm.isOn },
                    set: { isOn in Task { await model.setOn(alarm.id, isOn) } }
                ))
                .toggleStyle(GlassToggleStyle(showsLabel: false))
            }
        }
    }

    private var bedtimeCard: some View {
        let sleep = model.device.sleep
        let time = timeParts(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar)
        let reminder = timeDate(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar)
            .addingTimeInterval(-TimeInterval(sleep.remindMinutes * 60))
        let detail = sleep.isOn
            ? "Wind down at \(reminder.formatted(date: .omitted, time: .shortened))"
            : sleep.fromOtherDevice == true ? "From another device \u{00B7} off here" : "Set a bedtime reminder"
        return scheduleCard("Bedtime", time: time, detail: detail, open: { editingBedtime = true }) {
            Toggle("Bedtime reminder", isOn: Binding(
                get: { sleep.isOn },
                set: { isOn in
                    var updated = sleep
                    updated.isOn = isOn
                    Task { await model.save(updated) }
                }
            ))
            .toggleStyle(GlassToggleStyle(showsLabel: false))
        }
    }

    private func scheduleCard<Trailing: View>(
        _ title: String, time: (time: String, suffix: String)?, detail: String,
        open: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s1) {
                tileLabel(title)
                Spacer(minLength: 0)
                trailing().tint(theme.accent.color)
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                        Text(time?.time ?? "No alarm")
                            .font(time == nil ? Typeface.tileRow : Typeface.statNumber)
                            .monospacedDigit()
                        if let time, !time.suffix.isEmpty {
                            Text(time.suffix).font(Typeface.micro)
                        }
                    }
                    .foregroundStyle(theme.textPrimary.color)
                    Text(detail)
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens \(title.lowercased()) settings")
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func worldCard(at now: Date) -> some View {
        let theme = Theme.current
        let cities = model.items.shownCities
        return Button { onOpen(.world) } label: {
            GlassGroup {
                VStack(alignment: .leading, spacing: Space.s2) {
                    tileLabel("World")
                    if cities.isEmpty {
                        Text("No cities yet")
                            .font(Typeface.tileDetail)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ForEach(cities.prefix(2)) { city in
                        let parts = cityTime(city, at: now, calendar: model.calendar)
                        HStack(spacing: Space.s2) {
                            Text(city.name)
                            Spacer(minLength: 0)
                            Text(parts.suffix.isEmpty ? parts.time : "\(parts.time) \(parts.suffix)")
                                .monospacedDigit()
                            if let zone = city.timeZone {
                                Text(ClockMath.offset(of: zone, from: model.calendar.timeZone, at: now))
                                    .font(Typeface.tileDetail)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                    }
                }
                .padding(.vertical, Space.s1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityHint("Opens the world clock")
    }

    private func stats(at now: Date) -> some View {
        let stats = FocusStats.calculate(completedAt: model.focus.completedAt, now: now, calendar: model.calendar)
        let hours = stats.todayMinutes / 60
        let minutes = stats.todayMinutes % 60
        let today = hours == 0 ? "\(minutes)m" : "\(hours)h \(minutes)m"
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s3))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s2))
        return GlassGroup {
            layout {
                stat(today, label: "Focus today", alignment: .leading)
                stat(stats.streakDays == 1 ? "1 day" : "\(stats.streakDays) days", label: "Streak",
                     alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center)
                stat("\(stats.weeklyPercent)%", label: "Weekly goal",
                     alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            }
            .padding(.vertical, Space.s1)
        }
    }

    private func stat(_ value: String, label: String, alignment: Alignment) -> some View {
        let theme = Theme.current
        return VStack(spacing: Space.s1) {
            Text(value)
                .font(Typeface.statNumber)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
            Text(label)
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    private func tileLabel(_ title: String) -> some View {
        Text(title)
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .textCase(.uppercase)
            .foregroundStyle(Theme.current.textSecondary.color)
    }
}
