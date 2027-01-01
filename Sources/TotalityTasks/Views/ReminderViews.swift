@preconcurrency import MapKit
import Observation
import SwiftUI
import TotalityUI
#if canImport(UIKit)
import UIKit
#endif

/// A task's reminders: what's set, nagging, and why one can't ring when it can't. Matches the "nagging"
/// and "reminders off" boards.
struct RemindersSheet: View {
    let model: TasksModel
    let taskID: UUID
    let onDone: () -> Void
    @State private var editing: Editing?
    @State private var chosenMode: Mode?
    /// The place being set, and the reminder it changes (nil for a new one). Saved by Done.
    @State private var place: ReminderPlace?
    @State private var placeID: UUID?
    @State private var saved: ReminderPlace?
    @State private var moreOpen: Bool?

    struct Editing: Identifiable {
        let reminder: TaskReminder?
        var id: String { "time" + (reminder?.id.uuidString ?? "") }
    }

    enum Mode { case time, place }

    private var task: TaskItem? { model.tasks.first { $0.id == taskID } }
    private var isDirty: Bool { place != saved }
    private var canSave: Bool { !isDirty || place?.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }

    private var mode: Mode {
        if let chosenMode { return chosenMode }
        #if DEBUG
        if model.samplePage == "remind-place" { return .place }
        #endif
        let reminders = task?.reminders ?? []
        return reminders.contains(where: \.isPlace) && !reminders.contains(where: { !$0.isPlace }) ? .place : .time
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                if let task {
                    content(task)
                        .padding(Space.s4)
                }
            }
            .background(Backdrop())
            .safeAreaInset(edge: .bottom) {
                if model.tasks.contains(where: { $0.id == taskID }) {
                    HeaderPill("Done", isProminent: true, expands: true) { finish() }
                        .disabled(!canSave)
                        .padding(.horizontal, Space.s4)
                        .padding(.bottom, Space.s2)
                        .background(Backdrop())
                }
            }
            .sheetHeader("Remind me", close: "Cancel", onClose: onDone)
        }
        .tint(theme.accent.color)
        .task { await model.refreshReminderAccess() }
        #if DEBUG
        .onAppear {
            if model.samplePage == "remind-place", place == nil {
                let found = ReminderPlace(name: "REI, Salt Lake City", latitude: 40.7062, longitude: -111.8880)
                placeID = model.tasks.first { $0.id == taskID }?.reminders.first(where: \.isPlace)?.id
                saved = found
                place = found
                chosenMode = .place
            }
        }
        #endif
        // A swipe can't drop a place that isn't saved yet.
        .interactiveDismissDisabled(isDirty)
        .sheet(item: $editing) { editing in
            TimeReminderSheet(model: model, taskID: taskID, reminder: editing.reminder) { self.editing = nil }
        }
    }

    private func content(_ task: TaskItem) -> some View {
        let theme = Theme.current
        let access = model.reminderAccess
        let hasTime = task.reminders.contains { !$0.isPlace }
        let hasPlace = task.reminders.contains(where: \.isPlace)
        let snoozed = task.snoozedUntil.map { $0 > model.now } ?? false
        let showsMore = moreOpen ?? (snoozed || task.nagging != nil)
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text(task.displayTitle)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            badges(task)
            if !access.timeWorks, !task.reminders.isEmpty {
                OffNotice(
                    title: "Notifications are off for Totality",
                    text: "Your reminders are kept, but this iPhone won't show them. Turn on Allow Notifications in Settings.",
                    button: "Open Settings"
                )
            }
            if hasPlace || mode == .place, access.notifications != .denied, access.location == .whileUsing || access.location == .denied {
                OffNotice(
                    title: access.location == .denied ? "Location is off for Totality" : "Location is set to “While Using”",
                    text: "Place reminders need “Always”, so iOS can watch for the place while Totality is closed. Your location still never leaves the phone.",
                    button: "Change in Settings"
                )
            }
            let edited = mode == .place && place != nil ? task.reminders.first { $0.id == placeID } : nil
            let listed = task.reminders.filter { $0.id != edited?.id }
            if !listed.isEmpty {
                VStack(spacing: 0) {
                    ForEach(listed) { reminder in
                        reminderRow(reminder, task: task, paused: reminder.isPlace ? !access.placeWorks : !access.timeWorks)
                    }
                }
                .padding(.horizontal, Space.s3)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            }
            FlowRow {
                FilterPill("At a time", isSelected: mode == .time) {
                    chosenMode = .time
                    editing = Editing(reminder: nil)
                }
                FilterPill("At a place", isSelected: mode == .place) { chosenMode = .place }
            }
            if mode == .place {
                PlaceReminderEditor(saved: ReminderPlace.saved(in: model.tasks), place: $place)
                if let edited {
                    HeaderPill("Remove reminder", expands: true, isDestructive: true) { remove(edited) }
                }
            }
            if hasTime || hasPlace || mode == .place {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if hasTime { NaggingCard(model: model, task: task, showsDetail: false) }
                    if mode == .place {
                        Text("\(TaskReminderPlanner.placeLimit) places can ring at once")
                            .font(Typeface.body.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                    }
                }
            }
            if model.waitingReminders > 0 {
                WaitingRemindersLine(count: model.waitingReminders)
                Text("Finish a task or remove a reminder to make room.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if hasTime || snoozed {
                HeaderPill("More", systemImage: showsMore ? "chevron.up" : "chevron.down") { moreOpen = !showsMore }
                if showsMore {
                    if let until = task.snoozedUntil, until > model.now {
                        HStack(spacing: Space.s2) {
                            Label("Snoozed until " + until.formatted(date: .omitted, time: .shortened), systemImage: "moon.zzz")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                            Spacer()
                            HeaderPill("Ring again now") { Task { await model.change(taskID) { $0.snoozedUntil = nil } } }
                        }
                    }
                    if hasTime, task.nagging != nil { NaggingCard(model: model, task: task, showsToggle: false) }
                }
            }
        }
    }

    private func remove(_ reminder: TaskReminder) {
        if placeID == reminder.id {
            placeID = nil
            place = nil
            saved = nil
        }
        Task { await model.removeReminder(taskID, reminder.id) }
    }

    private func finish() {
        guard canSave else { return }
        guard isDirty, let place else { return onDone() }
        let reminder = TaskReminder(id: placeID ?? UUID(), kind: .place(place))
        Task {
            await model.replaceReminder(taskID, reminder)
            onDone()
        }
    }

    private func edit(_ reminder: TaskReminder) {
        guard case .place(let found) = reminder.kind else {
            editing = Editing(reminder: reminder)
            return
        }
        // What was already being set is kept before the editor moves to another reminder.
        if isDirty, canSave, let place {
            let draft = TaskReminder(id: placeID ?? UUID(), kind: .place(place))
            Task { await model.replaceReminder(taskID, draft) }
        }
        chosenMode = .place
        placeID = reminder.id
        saved = found
        place = found
    }

    private func badges(_ task: TaskItem) -> some View {
        FlowRow {
            if let deadline = task.deadline {
                let words = TaskText.deadline(deadline, today: model.today, in: model.calendar)
                    + (task.deadlineTime.map { " " + TaskText.time($0, in: model.calendar) } ?? "")
                Badge(text: words, isWarning: TaskRules.deadlineIsNear(task, today: model.today, in: model.calendar))
            }
            if let list = model.list(task.listID) { Badge(text: list.displayName) }
        }
    }

    private func reminderRow(_ reminder: TaskReminder, task: TaskItem, paused: Bool) -> some View {
        let theme = Theme.current
        let (icon, text, kind) = Self.describe(reminder, task: task, model: model)
        return HStack(spacing: Space.s3) {
            Button {
                edit(reminder)
            } label: {
                HStack(spacing: Space.s3) {
                    IconTile(systemImage: paused ? "bell.slash" : icon)
                    Text(text)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer(minLength: Space.s1)
                    Text(paused ? "Paused" : kind)
                        .font(Typeface.callout.weight(.regular))
                        .foregroundStyle(theme.textSecondary.color)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                remove(reminder)
            } label: {
                Image(systemName: "xmark")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
            }
            .buttonStyle(TextPress())
            .accessibilityLabel("Remove reminder")
        }
        .padding(.vertical, Space.s2)
    }

    /// The icon, the words and the kind of one reminder, as its row shows them.
    static func describe(_ reminder: TaskReminder, task: TaskItem, model: TasksModel) -> (String, String, String) {
        let calendar = model.calendar
        switch reminder.kind {
        case .at(let day, let time):
            return ("bell", TaskText.day(day, today: model.today, in: calendar) + ", " + TaskText.time(time, in: calendar), "At a time")
        case .beforeDeadline(let offset):
            let when = reminder.fireDate(for: task, in: calendar).map {
                TaskText.day(TaskDay($0, in: calendar), today: model.today, in: calendar) + ", " + TaskText.time(TaskTime($0, in: calendar), in: calendar)
            } ?? "Needs a deadline time"
            return ("bell", when, offset.name)
        case .place(let place):
            return ("mappin.and.ellipse", (place.onArrival ? "Arriving at " : "Leaving ") + place.name, "At a place")
        }
    }
}

/// A small pale label, like "Due today 11:59 PM" or a list's name.
struct Badge: View {
    let text: String
    var isWarning = false

    var body: some View {
        let theme = Theme.current
        Text(text)
            .font(Typeface.micro.weight(.semibold))
            .foregroundStyle(isWarning ? theme.danger.color : theme.textSecondary.color)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1)
            .neumorphic(.flat, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }
}

/// A rounded square holding a small accent icon.
struct IconTile: View {
    let systemImage: String

    var body: some View {
        let theme = Theme.current
        Image(systemName: systemImage)
            .font(Typeface.callout)
            .foregroundStyle(theme.accent.color)
            .fixedIcon()
            .frame(width: Space.s6, height: Space.s6)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(theme.highlight.color))
            .accessibilityHidden(true)
    }
}

/// Why reminders can't ring here, with the way to Settings.
struct OffNotice: View {
    let title: String
    let text: String
    let button: String

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .top, spacing: Space.s3) {
                IconTile(systemImage: "bell.slash")
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.body.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    Text(text)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            #if os(iOS)
            Button(button) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(theme.accent.color)
            .padding(.leading, Space.s6 + Space.s3)
            #endif
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// "Keep reminding me until it's done": how often, and when to give up.
struct NaggingCard: View {
    let model: TasksModel
    let task: TaskItem
    var showsToggle = true
    var showsDetail = true

    var body: some View {
        let theme = Theme.current
        let nagging = task.nagging
        VStack(alignment: .leading, spacing: Space.s3) {
            if showsToggle { Toggle(isOn: Binding(
                get: { nagging != nil },
                set: { on in Task { await model.setNagging(task.id, on ? Nagging() : nil) } }
            )) {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text("Keep reminding until it's done")
                        .font(Typeface.body.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                }
            }
            .tint(theme.accent.color) }
            if showsDetail, let nagging {
                SectionLabel("Remind again every")
                FlowRow {
                    ForEach(Nagging.intervals, id: \.self) { minutes in
                        OptionPill(title: minutes == 60 ? "1 hour" : "\(minutes) min", isOn: nagging.everyMinutes == minutes) {
                            var next = nagging
                            next.everyMinutes = minutes
                            Task { await model.setNagging(task.id, next) }
                        }
                    }
                }
                SectionLabel("Give up at")
                FlowRow {
                    giveUp("After 1 hour", .afterHours(1), nagging)
                    giveUp("After 3 hours", .afterHours(3), nagging)
                    giveUp("Midnight", .midnight, nagging)
                }
                preview(nagging)
            }
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    private func giveUp(_ title: String, _ value: Nagging.GiveUp, _ nagging: Nagging) -> some View {
        OptionPill(title: title, isOn: nagging.giveUp == value) {
            var next = nagging
            next.giveUp = value
            Task { await model.setNagging(task.id, next) }
        }
    }

    /// The first run, as dots with times.
    @ViewBuilder
    private func preview(_ nagging: Nagging) -> some View {
        let theme = Theme.current
        let calendar = model.calendar
        let first = task.reminders.compactMap { $0.fireDate(for: task, in: calendar) }.filter { $0 > model.now }.min()
        if let first {
            let run = nagging.run(from: first, in: calendar)
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: 0) {
                    ForEach(0..<min(run.count, 5), id: \.self) { index in
                        VStack(spacing: Space.s1) {
                            Circle()
                                .fill(index == 0 ? theme.accent.color : theme.highlight.color)
                                .frame(width: Space.s3, height: Space.s3)
                            Text(TaskText.time(TaskTime(run[index], in: calendar), in: calendar))
                                .font(Typeface.micro)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    if run.count > 5 {
                        Text("…").font(Typeface.micro).foregroundStyle(theme.textSecondary.color).frame(maxWidth: .infinity)
                    }
                }
                .accessibilityHidden(true)
                Text("\(run.count) reminders at most, from \(TaskText.time(TaskTime(first, in: calendar), in: calendar)) to \(stopWords(nagging, first)).")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    private func stopWords(_ nagging: Nagging, _ first: Date) -> String {
        switch nagging.giveUp {
        case .midnight: return "midnight"
        case .afterHours(let hours):
            return TaskText.time(TaskTime(first.addingTimeInterval(Double(hours) * 3600), in: model.calendar), in: model.calendar)
        }
    }
}

/// Sets a time reminder: a day and a time, or a moment before the deadline. Matches the "time reminder" board.
struct TimeReminderSheet: View {
    let model: TasksModel
    let taskID: UUID
    let reminder: TaskReminder?
    let onDone: () -> Void
    @State private var day: TaskDay
    @State private var time: TaskTime
    @State private var offset: TaskReminder.DeadlineOffset?
    @State private var pickingDay = false
    @State private var pickingTime = false

    static let times = [TaskTime(hour: 9)!, TaskTime(hour: 12)!, TaskTime(hour: 17)!, TaskTime(hour: 21)!]

    init(model: TasksModel, taskID: UUID, reminder: TaskReminder?, onDone: @escaping () -> Void) {
        self.model = model
        self.taskID = taskID
        self.reminder = reminder
        self.onDone = onDone
        let task = model.tasks.first { $0.id == taskID }
        var day = task?.when ?? model.today.adding(days: 1, in: model.calendar)
        var time = task?.time ?? TaskReminder.morning
        var offset: TaskReminder.DeadlineOffset?
        switch reminder?.kind {
        case .at(let d, let t):
            day = d
            time = t
        case .beforeDeadline(let o):
            offset = o
        default:
            break
        }
        _day = State(initialValue: day)
        _time = State(initialValue: time)
        _offset = State(initialValue: offset)
    }

    private var calendar: Calendar { model.calendar }

    var body: some View {
        let theme = Theme.current
        let task = model.tasks.first { $0.id == taskID }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if let task {
                        Text(task.displayTitle)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                    bigTime(task)
                    SectionLabel("Day")
                    FlowRow {
                        let today = model.today
                        OptionPill(title: "Today", isOn: offset == nil && day == today) { pick(today) }
                        OptionPill(title: "Tomorrow", isOn: offset == nil && day == today.adding(days: 1, in: calendar)) {
                            pick(today.adding(days: 1, in: calendar))
                        }
                        let third = today.adding(days: 2, in: calendar)
                        OptionPill(title: short(third), isOn: offset == nil && day == third) { pick(third) }
                        OptionPill(title: "Pick a date", isOn: pickingDay) { pickingDay.toggle() }
                    }
                    if pickingDay {
                        DateTimeField("Day", selection: dayBinding, in: model.today.start(in: calendar)..., displayedComponents: .date)
                            .look(.month)
                            .environment(\.calendar, calendar)
                            .environment(\.timeZone, calendar.timeZone)
                            .padding(Space.s4)
                            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    }
                    SectionLabel("Time")
                    FlowRow {
                        ForEach(Self.times, id: \.self) { choice in
                            OptionPill(title: TaskText.time(choice, in: calendar), isOn: offset == nil && time == choice) {
                                time = choice
                                offset = nil
                            }
                        }
                        OptionPill(title: "Other time", isOn: pickingTime) {
                            pickingTime.toggle()
                            offset = nil
                        }
                    }
                    if pickingTime {
                        DateTimeField("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                            .look(.wheel)
                            .environment(\.calendar, calendar)
                            .environment(\.timeZone, calendar.timeZone)
                            .frame(maxWidth: .infinity)
                    }
                    if let task, let deadline = task.deadline {
                        SectionLabel("Or before the deadline (" + TaskText.heading(deadline, today: model.today, in: calendar)
                            + (task.deadlineTime.map { ", " + TaskText.time($0, in: calendar) } ?? "") + ")")
                        FlowRow {
                            ForEach(TaskReminder.DeadlineOffset.allCases, id: \.self) { choice in
                                OptionPill(
                                    title: choice.name, isOn: offset == choice,
                                    isEnabled: choice != .hour || task.deadlineTime != nil
                                ) { offset = choice }
                            }
                        }
                        if task.deadlineTime == nil {
                            Text("“1 hour before” needs a time on the deadline.")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    if let task { alreadySet(task) }
                    Label("Set on this iPhone. It rings even with no signal.", systemImage: "lock")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.top, Space.s2)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Remind me", close: "Cancel", onClose: onDone) {
                HeaderPill("Save", isProminent: true) {
                    let kind: TaskReminder.Kind = offset.map { .beforeDeadline($0) } ?? .at(day, time)
                    let saved = TaskReminder(id: reminder?.id ?? UUID(), kind: kind)
                    Task {
                        await model.replaceReminder(taskID, saved)
                        onDone()
                    }
                }
            }
        }
        .tint(theme.accent.color)
    }

    private func bigTime(_ task: TaskItem?) -> some View {
        let theme = Theme.current
        let moment: Date? = if let offset, let task {
            TaskReminder(kind: .beforeDeadline(offset)).fireDate(for: task, in: calendar)
        } else {
            day.date(at: time, in: calendar)
        }
        return VStack(spacing: Space.s1) {
            if let moment {
                let fireDay = TaskDay(moment, in: calendar)
                Text(TaskText.day(fireDay, today: model.today, in: calendar))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Text(TaskText.time(TaskTime(moment, in: calendar), in: calendar))
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                Text(TaskText.heading(fireDay, today: TaskDay(year: 1, month: 1, day: 1), in: calendar))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                Text("Needs a deadline time").font(Typeface.body).foregroundStyle(theme.textSecondary.color)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }

    @ViewBuilder
    private func alreadySet(_ task: TaskItem) -> some View {
        let others = task.reminders.filter { !$0.isPlace && $0.id != reminder?.id }
        if !others.isEmpty {
            SectionLabel("Already set")
            VStack(spacing: 0) {
                ForEach(others) { other in
                    let (icon, text, kind) = RemindersSheet.describe(other, task: task, model: model)
                    HStack(spacing: Space.s3) {
                        IconTile(systemImage: icon)
                        Text(text).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                        Spacer()
                        Text(kind).font(Typeface.callout.weight(.regular)).foregroundStyle(Theme.current.textSecondary.color)
                    }
                    .padding(.vertical, Space.s2)
                }
            }
            .padding(.horizontal, Space.s3)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
    }

    private func pick(_ chosen: TaskDay) {
        day = chosen
        offset = nil
        pickingDay = false
    }

    private func short(_ day: TaskDay) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).day()
        style.timeZone = calendar.timeZone
        return day.start(in: calendar).addingTimeInterval(12 * 3600).formatted(style)
    }

    private var dayBinding: Binding<Date> {
        Binding(get: { day.start(in: calendar).addingTimeInterval(12 * 3600) }, set: {
            day = TaskDay($0, in: calendar)
            offset = nil
        })
    }

    private var timeBinding: Binding<Date> {
        Binding(get: { TaskDay(year: 2026, month: 1, day: 15).date(at: time, in: calendar) }, set: {
            time = TaskTime($0, in: calendar)
            offset = nil
        })
    }
}

/// Where, arriving or leaving, and how wide. Part of the Remind me sheet, which saves it on Done.
/// Location is asked for only when "Here" is tapped.
struct PlaceReminderEditor: View {
    let saved: [ReminderPlace]
    @Binding var place: ReminderPlace?
    @State private var locator = ReminderLocator()
    @State private var askingForLocation = false
    @State private var searching = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                Button {
                    searching = true
                } label: {
                    IconTile(systemImage: "mappin.and.ellipse").touchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pick a place")
                if place == nil {
                    Button { searching = true } label: {
                        Text("Pick a place")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } else {
                    TextField("Name", text: Binding(get: { place?.name ?? "" }, set: { place?.name = $0 }), prompt: .prompt("Name"))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityLabel("Place name")
                }
                Button {
                    searching = true
                } label: {
                    Image(systemName: "chevron.right")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedIcon()
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Find another place")
            }
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .disabled(locator.loading)
            FlowRow {
                ForEach(Array(saved.filter { !isAt($0) }.prefix(3)), id: \.self) { known in
                    FilterPill(known.name, isSelected: false) { choose(known) }
                }
                FilterPill("Here", systemImage: "location", isSelected: false) {
                    if locator.needsPermission { askingForLocation = true }
                    else { locator.locate() }
                }
            }
            if locator.loading {
                ProgressView()
            } else if locator.denied {
                OffNotice(title: "Location is off", text: "Arrival alerts need location access.", button: "Open Settings")
            } else if locator.failed {
                Text("Couldn’t find your location.").foregroundStyle(theme.danger.color)
            }
            if let current = place {
                PlaceMap(place: current)
                GlassGroup {
                    direction("When I arrive", arriving: true, current: current)
                    direction("When I leave", arriving: false, current: current)
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Radius · \(current.radiusFeet.formatted(.number.precision(.fractionLength(0)))) ft")
                        .font(Typeface.body.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    Slider(value: Binding(
                        get: { min(current.radiusFeet, ReminderPlace.feetRange.upperBound) },
                        set: { place?.radiusFeet = $0 }
                    ), in: ReminderPlace.feetRange, step: 1)
                    .accessibilityLabel("Radius")
                    .accessibilityValue("\(current.radiusFeet.rounded().formatted()) feet")
                    HStack(spacing: Space.s2) {
                        Text("100 ft")
                        Spacer()
                        Text("1,000 ft")
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            }
        }
        .sheet(isPresented: $searching) {
            PlaceSearch(saved: saved) { found in
                choose(found)
                searching = false
            }
        }
        .confirmationDialog("Use your location?", isPresented: $askingForLocation, titleVisibility: .visible) {
            Button("Allow while using app") { locator.locate() }
            Button("Enter address") { searching = true }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: locator.position) {
            if let position = locator.position { choose(position) }
        }
    }

    private func choose(_ found: ReminderPlace) {
        var chosen = found
        chosen.onArrival = place?.onArrival ?? true
        place = chosen
    }

    private func isAt(_ known: ReminderPlace) -> Bool {
        place?.latitude == known.latitude && place?.longitude == known.longitude
    }

    private func direction(_ title: String, arriving: Bool, current: ReminderPlace) -> some View {
        Button { place?.onArrival = arriving } label: {
            HStack {
                Text(title).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
                Spacer()
                ChoiceMark(isOn: current.onArrival == arriving)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(current.onArrival == arriving ? .isSelected : [])
    }
}

/// One foreground fix, requested only by the person choosing this reminder.
@MainActor @Observable
private final class ReminderLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    var loading = false
    var denied = false
    var failed = false
    var position: ReminderPlace?
    var needsPermission: Bool { manager.authorizationStatus == .notDetermined }

    override init() {
        super.init()
        manager.delegate = self
    }

    func locate() {
        position = nil
        loading = true
        failed = false
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: denied = true; loading = false
        default: manager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let status = self.manager.authorizationStatus
            denied = status == .denied || status == .restricted
            if loading, status != .notDetermined { locate() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let coordinate = locations.last?.coordinate
        Task { @MainActor in
            loading = false
            failed = coordinate == nil
            if let coordinate {
                position = ReminderPlace(name: "My location", latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in
            loading = false
            failed = true
        }
    }
}

/// The picked place on a map, with its ring.
struct PlaceMap: View {
    let place: ReminderPlace

    var body: some View {
        let theme = Theme.current
        let center = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        let span = max(1_000 * 0.3048, place.radius) * 3
        Map(position: .constant(.region(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span)))) {
            MapCircle(center: center, radius: place.radius)
                .foregroundStyle(theme.accent.color.opacity(0.15))
                .stroke(theme.accent.color, lineWidth: Space.hairline * 2)
            Marker(place.name, coordinate: center)
                .tint(theme.accent.color)
        }
        .allowsHitTesting(false)
        .frame(height: Space.s8 * 3)
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .accessibilityLabel("Map of \(place.name)")
    }
}

/// Finds a place by name through Apple Maps. Only the words typed go to Apple; where the person is
/// doesn't.
struct PlaceSearch: View {
    let saved: [ReminderPlace]
    let onPick: (ReminderPlace) -> Void
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SearchBox("Search for a place", text: $query)
                    ForEach(saved.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }, id: \.self) { place in
                        Button { onPick(place) } label: {
                            HStack(spacing: Space.s3) {
                                IconTile(systemImage: "mappin")
                                Text(place.name).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                Spacer()
                                Text("\(place.radiusFeet.rounded().formatted()) ft")
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            .padding(Space.s4)
                            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    if failed {
                        Text("Places couldn't be searched just now. Check the connection and try again.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    } else if results.isEmpty, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("No places found yet.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ForEach(Array(results.enumerated()), id: \.offset) { _, item in
                        Button {
                            let c = item.placemark.coordinate
                            onPick(ReminderPlace(name: item.name ?? "Place", latitude: c.latitude, longitude: c.longitude))
                        } label: {
                            HStack(spacing: Space.s3) {
                                IconTile(systemImage: "mappin")
                                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                    Text(item.name ?? "Place").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                    if let address = item.placemark.title {
                                        Text(address).font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .padding(Space.s4)
                            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Place", close: "Cancel", onClose: { dismiss() })
        }
        .tint(theme.accent.color)
        .task(id: query) {
            let words = query.trimmingCharacters(in: .whitespaces)
            guard words.count >= 2 else {
                results = []
                return
            }
            try? await Task.sleep(for: Motion.askingPause)
            guard !Task.isCancelled else { return }
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = words
            do {
                results = try await MKLocalSearch(request: request).start().mapItems
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                failed = (error as? MKError)?.code != .placemarkNotFound
            }
        }
        .fullSheet()
    }
}

/// Said wherever reminders are, so none is left out in silence when the iPhone is full.
struct WaitingRemindersLine: View {
    let count: Int

    var body: some View {
        Label(count == 1 ? "1 reminder is waiting for room" : "\(count) reminders are waiting for room",
              systemImage: "bell.badge")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }
}
