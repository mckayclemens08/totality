import SwiftUI
import TotalityCore
import UniformTypeIdentifiers
import TotalityUI

/// One alarm's time, days, date, name, sound and snooze. Leaving asks only when something changed.
struct AlarmEditor: View {
    let model: ClockModel
    let isNew: Bool
    let onDone: () -> Void
    private let original: ClockAlarm
    private let asksAtOnce: Bool
    @State private var alarm: ClockAlarm
    @State private var time: Date
    @State private var editingTime = false
    @State private var editingDate = false
    @State private var asking = false
    @State private var leaving = false

    init(model: ClockModel, alarm: ClockAlarm, isNew: Bool, changedFrom: ClockAlarm? = nil, onDone: @escaping () -> Void) {
        self.model = model
        self.isNew = isNew
        self.onDone = onDone
        original = changedFrom ?? alarm
        asksAtOnce = changedFrom != nil
        _alarm = State(initialValue: alarm)
        _time = State(initialValue: alarm.date ?? timeDate(hour: alarm.hour, minute: alarm.minute, calendar: model.calendar))
    }

    private var updatedAlarm: ClockAlarm { alarm.retimed(to: time, in: model.calendar) }
    private var isChanged: Bool { updatedAlarm.isEdited(from: original, in: model.calendar) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                ModuleHeader(isNew ? "New alarm" : "Alarm", backTitle: "Back", onBack: leave) {
                    HeaderButton("Save", systemImage: "checkmark", action: save)
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                ScrollView {
                    VStack(spacing: Space.s3) {
                        bigTime
                        if alarm.date == nil {
                            WeekdayPicker(days: $alarm.weekdays, calendar: model.calendar)
                        }
                        if !isNew, model.failed.contains(alarm.id) {
                            Label("Not set. iOS didn't take this alarm.", systemImage: "exclamationmark.triangle.fill")
                                .font(Typeface.caption.weight(.semibold))
                                .foregroundStyle(theme.danger.color)
                        }
                        settings
                        Text((model.ringsAsAlarm ? "Alarms ring through silent mode and Focus. " : "")
                             + "The name is encrypted and shows on your Lock Screen when it rings. Alarms sync across your devices, off on new ones until you turn them on.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        if let source = alarm.source {
                            AlarmSourceRow(model: model, source: source, onOpened: onDone)
                        }
                        if !isNew {
                            HeaderPill("Delete alarm", expands: true, isDestructive: true) {
                                Task { await model.deleteAlarm(alarm.id) }
                                onDone()
                            }
                        }
                    }
                    .padding(Space.s4)
                }
                .topScrollFade()
            }
            .background(Backdrop())
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        .interactiveDismissDisabled(isChanged)
        .onAppear { if asksAtOnce { asking = true } }
        .sheet(isPresented: $asking, onDismiss: { if leaving { onDone() } }) { question }
        .sheet(isPresented: $editingTime) {
            VStack(spacing: Space.s3) {
                picker
                ringsIn
            }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .sheetHeader("Alarm time", onClose: { editingTime = false })
                .halfSheet()
        }
        .sheet(isPresented: $editingDate) {
            VStack(spacing: Space.s3) {
                DateTimeField("Rings once on", selection: Binding(get: { alarm.date ?? nextDay }, set: choose), in: Date()..., displayedComponents: .date)
                    .font(Typeface.body)
                    .itemCard()
                if alarm.date != nil {
                    ClockButton(title: "No date") {
                        alarm.date = nil
                        editingDate = false
                    }
                } else {
                    ClockButton(title: "Use this date", isProminent: true) {
                        choose(nextDay)
                        editingDate = false
                    }
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .sheetHeader("Date instead", onClose: { editingDate = false })
            .halfSheet()
        }
        .tint(theme.accent.color)
    }

    /// The soonest day this time is still ahead.
    private var nextDay: Date {
        let plain = alarm.retimed(to: time, in: model.calendar)
        return ClockMath.nextFire(of: ClockAlarm(hour: plain.hour, minute: plain.minute), after: model.now, in: model.calendar) ?? model.now
    }

    private func choose(_ day: Date) {
        let parts = model.calendar.dateComponents([.hour, .minute], from: time)
        time = model.calendar.date(bySettingHour: parts.hour ?? 7, minute: parts.minute ?? 0, second: 0, of: day) ?? day
        alarm.date = time
    }

    private var bigTime: some View {
        let theme = Theme.current
        let shown = updatedAlarm
        let parts = timeParts(hour: shown.hour, minute: shown.minute, calendar: model.calendar)
        return Button { editingTime = true } label: {
            VStack(spacing: Space.s1) {
                Text(parts.time).font(Typeface.heroNumber).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
                    .foregroundStyle(theme.textPrimary.color)
                if !parts.suffix.isEmpty {
                    Text(parts.suffix.uppercased()).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
                ringsIn
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityHint("Change the alarm time")
    }

    private var switchedOn: ClockAlarm {
        var shown = updatedAlarm
        shown.isOn = true
        return shown
    }

    /// How long until the time on screen rings, kept up with the minute.
    private var ringsIn: some View {
        TimelineView(.everyMinute) { _ in
            if let next = ClockMath.nextFire(of: switchedOn, after: model.now, in: model.calendar) {
                Text("Rings \(ClockMath.until(next, from: model.now))")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }

    private var settings: some View {
        let theme = Theme.current
        return GlassGroup {
            VStack(spacing: 0) {
                Button { editingDate = true } label: {
                    ClockValueRow(label: "Date instead", value: alarm.date.map { $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) } ?? "None")
                }
                .buttonStyle(SoftPress())
                Divider()
                HStack(spacing: Space.s2) {
                    Text("Name")
                    Spacer(minLength: Space.s2)
                    TextField("Alarm name", text: $alarm.label, prompt: .prompt("Alarm name"))
                        .multilineTextAlignment(.trailing)
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHint("Shown on your Lock Screen when the alarm rings")
                }
                .frame(minHeight: Metric.headerButton)
                .padding(.vertical, Space.s1)
                Divider()
                NavigationLink {
                    SoundPicker(model: model, sound: $alarm.sound)
                } label: {
                    ClockValueRow(label: "Sound", value: model.soundName(alarm.sound))
                }
                if model.ringsAsAlarm {
                    Divider()
                    Toggle("Snooze", isOn: $alarm.snoozes)
                        .frame(minHeight: Metric.headerButton)
                        .padding(.vertical, Space.s1)
                        .accessibilityHint("Snoozes for nine minutes")
                }
            }
            .font(Typeface.tileRow)
            .foregroundStyle(theme.textPrimary.color)
        }
    }

    /// Asked on the way out, when something changed.
    private var question: some View {
        let theme = Theme.current
        var retimedOnly = original
        retimedOnly.hour = updatedAlarm.hour
        retimedOnly.minute = updatedAlarm.minute
        retimedOnly.date = updatedAlarm.date
        let isTime = retimedOnly == updatedAlarm && (original.hour, original.minute) != (updatedAlarm.hour, updatedAlarm.minute)
        let parts = timeParts(hour: updatedAlarm.hour, minute: updatedAlarm.minute, calendar: model.calendar)
        return VStack(spacing: Space.s3) {
            if isTime {
                Text("You changed it to \(parts.time).")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.bottom, Space.s3)
            }
            ClockButton(title: "Keep", isProminent: true) {
                Task { [saved = updatedAlarm] in await model.save(saved) }
                leaving = true
                asking = false
            }
            ClockButton(title: "Throw away") {
                leaving = true
                asking = false
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheetHeader(isTime ? "Keep the new time?" : "Keep your changes?", onClose: { asking = false })
        .halfSheet()
    }

    @ViewBuilder private var picker: some View {
        if alarm.date != nil {
            DateTimeField("Rings once", selection: Binding(get: { time }, set: { time = $0; alarm.date = $0 }), in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .font(Typeface.body)
                .itemCard()
        } else {
            DateTimeField("Time", selection: $time, displayedComponents: .hourAndMinute)
                .look(.wheel)
                .frame(maxWidth: .infinity)
                .itemCard()
        }
    }

    private func leave() {
        if isChanged { asking = true } else { onDone() }
    }

    private func save() {
        let saved = updatedAlarm
        Task { await model.save(saved) }
        onDone()
    }
}

/// iOS's sound, Totality's tones, and the person's own.
struct SoundPicker: View {
    let model: ClockModel
    @Binding var sound: ClockSound
    @State private var importing = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                VStack(spacing: 0) {
                    row("Standard", .standard)
                    ForEach(ClockTone.allCases, id: \.self) { tone in row(tone.name, .tone(tone)) }
                }
                .itemCard()
                SectionLabel("Your sounds").padding(.top, Space.s2)
                if !model.ownSounds.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(model.ownSounds) { own in
                            row(own.name, .own(own.id))
                                .contextMenu {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        if sound == .own(own.id) { sound = .standard }
                                        Task { await model.removeSound(own.id) }
                                    }
                                }
                        }
                    }
                    .itemCard()
                }
                ClockButton(title: "Add a sound", systemImage: "plus") { importing = true }
                Text("Your sounds stay on this iPhone, unencrypted, so iOS can play them with Totality closed. Up to 30 seconds is kept.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .pushedHeader("Sound")
        .picksFiles(isPresented: $importing, types: [.audio]) { urls in
            guard let url = urls.first else { return }
            Task { await model.addSound(from: url, named: url.deletingPathExtension().lastPathComponent) }
        }
    }

    private func row(_ name: String, _ choice: ClockSound) -> some View {
        let theme = Theme.current
        return Button {
            sound = choice
        } label: {
            HStack(spacing: Space.s2) {
                Text(name).foregroundStyle(theme.textPrimary.color)
                Spacer()
                if sound == choice {
                    Image(systemName: "checkmark").foregroundStyle(theme.accent.color).accessibilityLabel("Chosen")
                }
            }
            .font(Typeface.body)
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }
}

/// Bedtime and wake-up: the wake-up rings as an alarm, the reminder before bed is a notification.
struct BedtimeSheet: View {
    let model: ClockModel
    let onDone: () -> Void
    @State private var sleep: SleepSchedule
    @State private var bed: Date
    @State private var wake: Date
    @State private var editing: Part?

    private enum Part { case bed, up }

    init(model: ClockModel, sleep: SleepSchedule, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
        _sleep = State(initialValue: sleep)
        _bed = State(initialValue: timeDate(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar))
        _wake = State(initialValue: timeDate(hour: sleep.wakeHour, minute: sleep.wakeMinute, calendar: model.calendar))
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s3) {
                    HStack(spacing: Space.s3) {
                        card("Bed", .bed, bed)
                        card("Up", .up, wake)
                    }
                    if let editing {
                        DateTimeField(editing == .bed ? "Bedtime" : "Wake up", selection: editing == .bed ? $bed : $wake, displayedComponents: .hourAndMinute)
                            .font(Typeface.body)
                            .itemCard()
                    }
                    GlassGroup {
                        VStack(spacing: 0) {
                            ClockValueRow(label: "Sleep", value: ClockMath.length(updated.sleepMinutes * 60))
                                .accessibilityElement(children: .combine)
                            Divider()
                            Toggle("On", isOn: $sleep.isOn)
                                .frame(minHeight: Metric.headerButton)
                                .padding(.vertical, Space.s1)
                            Divider()
                            Toggle("Every day", isOn: Binding(
                                get: { sleep.weekdays.count == 7 },
                                set: { sleep.weekdays = $0 ? Set(1...7) : [2, 3, 4, 5, 6] }
                            ))
                            .frame(minHeight: Metric.headerButton)
                            .padding(.vertical, Space.s1)
                            if sleep.weekdays.count != 7 {
                                WeekdayPicker(days: $sleep.weekdays, calendar: model.calendar)
                                    .padding(.bottom, Space.s2)
                            }
                            Divider()
                            PickerRow("Remind me", selection: $sleep.remindMinutes) {
                                ForEach([0, 15, 30, 45, 60], id: \.self) { minutes in
                                    Text(minutes == 0 ? "At bedtime" : "\(minutes) min before").tag(minutes)
                                }
                            }
                            .frame(minHeight: Metric.headerButton)
                            .padding(.vertical, Space.s1)
                            Divider()
                            NavigationLink {
                                SoundPicker(model: model, sound: $sleep.sound)
                            } label: {
                                ClockValueRow(label: "Wake-up sound", value: model.soundName(sleep.sound))
                            }
                        }
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                    }
                    Text(model.ringsAsAlarm
                         ? "The wake-up rings as an alarm. The bedtime reminder is a notification, so the silent switch mutes it."
                         : "On \(SystemAlarms.systemName) the wake-up and the bedtime reminder both come as notifications, which the silent switch mutes.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Bedtime", onClose: onDone) {
                HeaderButton("Save", systemImage: "checkmark") {
                    let saved = updated
                    Task { await model.save(saved) }
                    onDone()
                }
            }
        }
        .tint(theme.accent.color)
        .halfSheet()
    }

    private func card(_ title: String, _ part: Part, _ date: Date) -> some View {
        let theme = Theme.current
        let clock = model.calendar.dateComponents([.hour, .minute], from: date)
        let parts = timeParts(hour: clock.hour ?? 0, minute: clock.minute ?? 0, calendar: model.calendar)
        return Button { editing = editing == part ? nil : part } label: {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(title).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                Text(parts.time).font(Typeface.number).monospacedDigit().foregroundStyle(theme.textPrimary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(title) \(parts.time) \(parts.suffix)")
    }

    private var updated: SleepSchedule {
        var value = sleep
        let bedParts = model.calendar.dateComponents([.hour, .minute], from: bed)
        let wakeParts = model.calendar.dateComponents([.hour, .minute], from: wake)
        value.bedHour = bedParts.hour ?? value.bedHour
        value.bedMinute = bedParts.minute ?? value.bedMinute
        value.wakeHour = wakeParts.hour ?? value.wakeHour
        value.wakeMinute = wakeParts.minute ?? value.wakeMinute
        return value
    }
}

private struct AlarmSourceRow: View {
    let model: ClockModel
    let source: TaskSource
    let onOpened: () -> Void

    @State private var opening = false
    @State private var problem: String?
    @State private var confirmedMissing = false

    private var availability: TaskSourceAvailability {
        if confirmedMissing { return .missing }
        return model.availability(of: source)
    }

    var body: some View {
        let theme = Theme.current
        return GlassGroup {
            if availability == .missing {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Label("Original \(source.sourceNoun) is no longer here.", systemImage: "link")
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                    Text("Deleting the \(source.sourceNoun) or alarm never deletes the other.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s2)
            } else {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Button(action: open) {
                        HStack(spacing: Space.s3) {
                            Image(systemName: "link")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.accent.color)
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text("Set from \(source.title).")
                                    .font(Typeface.callout.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(2)
                                Text(source.sourceModuleName)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if opening {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(Typeface.caption.weight(.semibold))
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .disabled(opening)

                    if let problem {
                        Text(problem)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(.vertical, Space.s2)
            }
        }
    }

    private func open() {
        guard !opening else { return }
        opening = true
        problem = nil
        Task {
            let result = await model.openSource(source)
            opening = false
            switch result {
            case .available:
                onOpened()
            case .missing:
                withMotion(Motion.snappy) { confirmedMissing = true }
            case .unavailable, nil:
                problem = "Original \(source.sourceNoun) is currently unavailable."
            }
        }
    }
}

extension TaskSource {
    var sourceModuleName: String {
        switch module {
        case .tasks: "Tasks"
        case .calendar: "Calendar"
        case .mail: "Mail"
        case .messages: "Messages"
        case .photos: "Photos"
        case .reader: "Reader"
        case .web: "Web"
        case .contacts: "Contacts"
        case .social: "Social"
        case .hiking: "Hiking"
        case .health: "Health"
        case .groups: "Groups"
        case .news: "News"
        case .weather: "Weather"
        case .clock: "Clock"
        case .player: "Music"
        case .ai: "Ask Totality"
        case .calls: "Calls"
        case .money: "Money"
        }
    }

    var sourceNoun: String {
        switch module {
        case .tasks: "task"
        case .calendar: "event"
        case .mail: "conversation"
        case .messages: "chat"
        default: "item"
        }
    }
}
