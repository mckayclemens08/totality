import SwiftUI
import TotalityCore
import UniformTypeIdentifiers
import TotalityUI

/// One alarm's time, label, days, snooze and sound.
struct AlarmEditor: View {
    let model: ClockModel
    let isNew: Bool
    let onDone: () -> Void
    private let originalLabel: String
    @State private var alarm: ClockAlarm
    @State private var time: Date
    @State private var editingTime = false
    @State private var editingBedtime = false
    @State private var confirmingDelete = false
    @State private var confirmsDiscard = false

    private var hasLabelChanges: Bool { alarm.label != originalLabel }

    init(model: ClockModel, alarm: ClockAlarm, isNew: Bool, onDone: @escaping () -> Void) {
        self.model = model
        self.isNew = isNew
        self.onDone = onDone
        originalLabel = alarm.label
        _alarm = State(initialValue: alarm)
        _time = State(initialValue: alarm.date ?? timeDate(hour: alarm.hour, minute: alarm.minute, calendar: model.calendar))
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s2) {
                ModuleHeader(isNew ? "New alarm" : "Edit alarm", onBack: nil) {
                    HeaderPill("Save", isProminent: true, action: save)
                }
                .overlay(alignment: .leading) {
                    HeaderButton("Cancel", systemImage: "xmark") {
                        if hasLabelChanges { confirmsDiscard = true } else { onDone() }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        timeCard
                        if alarm.date == nil {
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s2) {
                                    Text("Repeat")
                                        .font(Typeface.tileLabel)
                                        .tracking(Typeface.tileLabelTracking)
                                        .textCase(.uppercase)
                                        .foregroundStyle(theme.textSecondary.color)
                                    WeekdayPicker(days: $alarm.weekdays, calendar: model.calendar)
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                        settings
                        if let source = alarm.source {
                            AlarmSourceRow(model: model, source: source, onOpened: onDone)
                        }
                        if !isNew {
                            HeaderPill("Delete alarm…", expands: true) { confirmingDelete = true }
                                .confirmationDialog("Delete this alarm?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                                    Button("Delete permanently", role: .destructive) {
                                        Task { await model.deleteAlarm(alarm.id) }
                                        onDone()
                                    }
                                    Button("Cancel", role: .cancel) {}
                                }
                        }
                    }
                    .padding(Space.s4)
                }
            }
            .background(Backdrop())
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        .interactiveDismissDisabled(hasLabelChanges)
        .confirmationDialog("Discard changes to the alarm?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive, action: onDone)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $editingTime) {
            VStack(spacing: Space.s3) {
                ModuleHeader("Alarm time", onBack: nil) {
                    HeaderPill("Done", isProminent: true) { editingTime = false }
                }
                picker
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Backdrop())
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $editingBedtime) {
            BedtimeSheet(model: model, sleep: model.device.sleep) { editingBedtime = false }
        }
        .tint(theme.accent.color)
    }

    private var timeCard: some View {
        let theme = Theme.current
        let alarm = updatedAlarm
        let parts = timeParts(hour: alarm.hour, minute: alarm.minute, calendar: model.calendar)
        let now = model.now
        let next = ClockMath.nextFire(of: alarm, after: now, in: model.calendar)
        return Button { editingTime = true } label: {
            VStack(spacing: Space.s2) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text(parts.time).font(Typeface.heroNumber).monospacedDigit()
                    if !parts.suffix.isEmpty {
                        Text(parts.suffix.uppercased()).font(Typeface.title)
                    }
                }
                .foregroundStyle(theme.textPrimary.color)
                Text(next.map { "Rings \(ClockMath.until($0, from: now))" } ?? "Choose when this alarm rings")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityHint("Change the alarm time")
    }

    private var settings: some View {
        let theme = Theme.current
        let sleep = model.device.sleep
        let bed = timeParts(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar)
        let bedtime = bed.suffix.isEmpty ? bed.time : "\(bed.time) \(bed.suffix)"
        return GlassGroup {
            VStack(spacing: Space.s3) {
                HStack {
                    Text("Label")
                    Spacer(minLength: Space.s2)
                    TextField("Alarm name", text: $alarm.label)
                        .multilineTextAlignment(.trailing)
                        .raisedField()
                        .accessibilityHint("Shown on your Lock Screen when the alarm rings")
                }
                NavigationLink {
                    SoundPicker(model: model, sound: $alarm.sound)
                } label: {
                    settingRow("Sound", value: model.soundName(alarm.sound))
                }
                if model.ringsAsAlarm {
                    Toggle("Snooze", isOn: $alarm.snoozes)
                        .accessibilityHint("Snoozes for nine minutes")
                }
                Button { editingBedtime = true } label: {
                    settingRow("Bedtime reminder", value: sleep.isOn ? bedtime : "Off")
                }
                .buttonStyle(SoftPress())
            }
            .font(Typeface.tileRow)
            .foregroundStyle(theme.textPrimary.color)
            .padding(.vertical, Space.s2)
        }
    }

    private func settingRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: Space.s2)
            Text(value).foregroundStyle(Theme.current.textSecondary.color)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var picker: some View {
        if alarm.date != nil {
            DateTimeField("Rings once", selection: $time, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .font(Typeface.body)
                .itemCard()
        } else {
            DateTimeField("Time", selection: $time, displayedComponents: .hourAndMinute)
                .labelsHidden()
                #if os(iOS)
                .datePickerStyle(.wheel)
                #endif
                .frame(maxWidth: .infinity)
                .itemCard()
        }
    }

    private var updatedAlarm: ClockAlarm {
        var saved = alarm
        let parts = model.calendar.dateComponents([.hour, .minute], from: time)
        saved.hour = parts.hour ?? saved.hour
        saved.minute = parts.minute ?? saved.minute
        if saved.date != nil { saved.date = time }
        saved.isOn = true
        return saved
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
                Text("Chime, Pulse and Rise are made on this iPhone from plain tones, so they're free to use.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Text("Your sounds").clockHeading().padding(.top, Space.s2)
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
        .navigationTitle("Sound")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            Task { await model.addSound(from: url, named: url.deletingPathExtension().lastPathComponent) }
        }
    }

    private func row(_ name: String, _ choice: ClockSound) -> some View {
        let theme = Theme.current
        return Button {
            sound = choice
        } label: {
            HStack {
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

    init(model: ClockModel, sleep: SleepSchedule, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
        _sleep = State(initialValue: sleep)
        _bed = State(initialValue: timeDate(hour: sleep.bedHour, minute: sleep.bedMinute, calendar: model.calendar))
        _wake = State(initialValue: timeDate(hour: sleep.wakeHour, minute: sleep.wakeMinute, calendar: model.calendar))
    }

    var body: some View {
        let theme = Theme.current
        let current = updated
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Toggle("Bedtime and wake-up", isOn: $sleep.isOn)
                        .font(Typeface.headline)
                        .tint(theme.accent.color)
                        .itemCard()
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text("Sleep").font(Typeface.caption.weight(.semibold)).foregroundStyle(theme.textSecondary.color)
                        Text(ClockMath.length(current.sleepMinutes * 60))
                            .font(Typeface.title.weight(.bold))
                            .foregroundStyle(theme.textPrimary.color)
                    }
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .selectionWash(true, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                    VStack(spacing: Space.s3) {
                        DateTimeField("Bedtime", selection: $bed, displayedComponents: .hourAndMinute)
                        DateTimeField("Wake up", selection: $wake, displayedComponents: .hourAndMinute)
                    }
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .itemCard()
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Wake-up days").clockHeading()
                        WeekdayPicker(days: $sleep.weekdays, calendar: model.calendar)
                    }
                    VStack(spacing: Space.s3) {
                        Picker("Remind me before bed", selection: $sleep.remindMinutes) {
                            ForEach([0, 15, 30, 45, 60], id: \.self) { minutes in
                                Text(minutes == 0 ? "At bedtime" : "\(minutes) min").tag(minutes)
                            }
                        }
                        NavigationLink {
                            SoundPicker(model: model, sound: $sleep.sound)
                        } label: {
                            HStack {
                                Text("Wake-up sound").foregroundStyle(theme.textPrimary.color)
                                Spacer()
                                Text(model.soundName(sleep.sound)).foregroundStyle(theme.textSecondary.color)
                                Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .itemCard()
                    Text(model.ringsAsAlarm
                         ? "The wake-up rings as an alarm. The bedtime reminder is a notification, so the silent switch mutes it."
                         : "On \(SystemAlarms.systemName) the wake-up and the bedtime reminder both come as notifications, which the silent switch mutes.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Bedtime")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let saved = updated
                        Task { await model.save(saved) }
                        onDone()
                    }
                }
            }
        }
        .tint(theme.accent.color)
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
                                Text("\(source.sourceModuleName) · tap to open")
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
