import SwiftUI
import TotalityUI

/// Picks a task's When or Deadline: the usual choices first, then any day.
struct ScheduleSheet: View {
    let model: TasksModel
    let target: ScheduleTarget
    let onDone: () -> Void
    @State private var day = Date()
    /// The deadline's optional time, which "1 hour before" counts back from.
    @State private var deadlineTime: Date?

    @State private var picksDay = false
    @State private var editingRepeat = false
    @State private var editingDeadline = false

    var body: some View {
        switch target.kind {
        case .when: whenPage
        case .deadline: deadlinePicker
        case .move: MoveSheet(model: model, ids: Set(target.ids), onDone: onDone)
        case .remind: RemindersSheet(model: model, taskID: target.id, onDone: onDone)
        }
    }

    /// The day choices, then what goes with a day. A day tapped is saved and closes, as it always has.
    private var whenPage: some View {
        let today = model.today
        let calendar = model.calendar
        let task = model.tasks.first { $0.id == target.id }
        let tomorrow = today.adding(days: 1, in: calendar)
        let weekend = Self.weekend(from: today, in: calendar)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    FlowRow {
                        choice("Today", isOn: task?.when == today && task?.isEvening == false) { .day(today, evening: false) }
                        choice("This evening", isOn: task?.when == today && task?.isEvening == true) { .day(today, evening: true) }
                        choice("Tomorrow", isOn: task?.when == tomorrow) { .day(tomorrow, evening: false) }
                        choice("Weekend", isOn: task?.when == weekend && weekend != today && weekend != tomorrow) { .day(weekend, evening: false) }
                        FilterPill("Pick a day", isSelected: picksDay) { picksDay.toggle() }
                        choice("Anytime", isOn: task?.when == nil && task?.place == .anytime) { .anytime }
                        choice("Someday", isOn: task?.place == .someday) { .someday }
                    }
                    if picksDay {
                        DateTimeField("Day", selection: Binding(get: { day }, set: { new in
                            day = new
                            Task { await model.schedule(target.ids, .day(TaskDay(new, in: calendar), evening: false)) }
                        }), displayedComponents: .date)
                        .look(.month)
                        .environment(\.calendar, calendar)
                        .environment(\.timeZone, calendar.timeZone)
                        .padding(Space.s4)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    }
                    if let task {
                        GlassGroup {
                            TaskTimeControl(time: Binding(get: { task.time }, set: { time in
                                change { item in
                                    if item.when == nil { item.when = today; item.place = .anytime }
                                    item.time = time
                                }
                            }), calendar: calendar)
                            Menu {
                                ForEach(Self.blocks, id: \.self) { minutes in
                                    Button(Self.blockName(minutes)) {
                                        change { item in
                                            item.blockMinutes = minutes
                                            guard minutes != nil else { return }
                                            if item.when == nil { item.when = today; item.place = .anytime }
                                            if item.time == nil { item.time = TaskTime(hour: 9) }
                                        }
                                    }
                                }
                            } label: {
                                SettingsRow("Block time", value: Self.blockName(task.blockMinutes), systemImage: "calendar", hasChevron: false)
                            }
                            Button { editingRepeat = true } label: {
                                SettingsRow("Repeat", value: task.repeatRule?.shortSummary(in: calendar) ?? "Never", systemImage: "repeat", hasChevron: false)
                            }
                            .buttonStyle(SoftPress())
                            Button { editingDeadline = true } label: {
                                SettingsRow("Deadline", value: task.deadline.map { TaskText.day($0, today: today, in: calendar) } ?? "None",
                                            systemImage: "flag", hasChevron: false)
                            }
                            .buttonStyle(SoftPress())
                        }
                    }
                    HeaderPill("Done", isProminent: true, expands: true, action: onDone)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("When", close: "Cancel", onClose: onDone)
        }
        .tint(Theme.current.accent.color)
        .repeatChoices(model: model, taskID: target.id, isPresented: $editingRepeat)
        .sheet(isPresented: $editingDeadline) {
            ScheduleSheet(model: model, target: ScheduleTarget(id: target.id, kind: .deadline, others: target.others)) {
                editingDeadline = false
            }
        }
        .onAppear { day = (task?.when ?? today).start(in: calendar).addingTimeInterval(12 * 3600) }
    }

    static let blocks: [Int?] = [nil, 15, 30, 60, 120]

    static func blockName(_ minutes: Int?) -> String {
        guard let minutes else { return "None" }
        if minutes < 60 || minutes % 60 != 0 { return "\(minutes) min" }
        return minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
    }

    /// The coming Saturday, or today on a Saturday.
    static func weekend(from today: TaskDay, in calendar: Calendar) -> TaskDay {
        today.adding(days: (7 - today.weekday(in: calendar)) % 7, in: calendar)
    }

    private func change(_ edit: @escaping (inout TaskItem) -> Void) {
        Task { for id in target.ids { await model.change(id, edit) } }
    }

    private func choice(_ name: String, isOn: Bool, _ choice: @escaping () -> ScheduleChoice) -> some View {
        FilterPill(name, isSelected: isOn) {
            Task {
                await model.schedule(target.ids, choice())
                onDone()
            }
        }
    }

    private var deadlinePicker: some View {
        let theme = Theme.current
        let today = model.today
        let calendar = model.calendar
        let task = model.tasks.first { $0.id == target.id }
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    DateTimeField("Deadline", selection: $day, displayedComponents: .date)
                        .look(.month)
                        .environment(\.calendar, calendar)
                        .environment(\.timeZone, calendar.timeZone)
                        .padding(Space.s4)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    if target.kind == .deadline {
                        HStack(spacing: Space.s2) {
                            Toggle("At a time", isOn: Binding(
                                get: { deadlineTime != nil },
                                set: { deadlineTime = $0 ? TaskDay(year: 2026, month: 1, day: 15).date(at: TaskTime(hour: 17)!, in: calendar) : nil }
                            ))
                            .font(Typeface.body)
                            .tint(theme.accent.color)
                            if let chosen = deadlineTime {
                                DateTimeField("Time", selection: Binding(get: { chosen }, set: { deadlineTime = $0 }), displayedComponents: .hourAndMinute)
                                    .hidingLabel()
                                    .environment(\.calendar, calendar)
                                    .environment(\.timeZone, calendar.timeZone)
                            }
                        }
                        .raisedField()
                    }
                    if task?.deadline != nil {
                        HeaderPill("Remove deadline", expands: true, isDestructive: true) {
                            Task {
                                for id in target.ids {
                                    await model.change(id) {
                                        $0.deadline = nil
                                        $0.deadlineTime = nil
                                    }
                                }
                                onDone()
                            }
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Deadline", close: "Cancel", onClose: onDone) {
                HeaderPill("Save", isProminent: true) {
                    let chosen = TaskDay(day, in: calendar)
                    Task {
                            let time = deadlineTime.map { TaskTime($0, in: calendar) }
                            for id in target.ids {
                                await model.change(id) {
                                    $0.deadline = chosen
                                    $0.deadlineTime = time
                                }
                            }
                        onDone()
                    }
                }
            }
        }
        .tint(theme.accent.color)
        .onAppear {
            let current = task?.deadline
            day = (current ?? today).start(in: calendar).addingTimeInterval(12 * 3600)
            if let time = task?.deadlineTime {
                deadlineTime = TaskDay(year: 2026, month: 1, day: 15).date(at: time, in: calendar)
            }
        }
    }
}

extension DestinationChoice {
    var isList: Bool {
        if case .list = destination { return true }
        return false
    }
}

extension View {
    /// The quick repeat choices. "Custom" opens the full picker: intervals, days and how it ends.
    func repeatChoices(model: TasksModel, taskID: UUID, isPresented: Binding<Bool>) -> some View {
        modifier(RepeatChoices(model: model, taskID: taskID, isPresented: isPresented))
    }
}

private struct RepeatChoices: ViewModifier {
    let model: TasksModel
    let taskID: UUID
    @Binding var isPresented: Bool
    @State private var custom = false

    func body(content: Content) -> some View {
        let task = model.tasks.first { $0.id == taskID }
        let rule = task?.repeatRule
        content
            .confirmationDialog("Repeat", isPresented: $isPresented, titleVisibility: .visible) {
                ForEach(RepeatRule.Unit.allCases, id: \.self) { unit in
                    Button("Every \(unit.rawValue)") {
                        let day = task.flatMap(TaskRepeats.anchor(of:)) ?? model.today
                        set(.choosing(unit, replacing: rule, on: day, in: model.calendar))
                    }
                }
                if let rule {
                    Button(rule.kind == .afterFinish ? "After I finish ✓" : "After I finish") { set(rule.togglingAfterFinish()) }
                    Button("Skip the next one") { Task { await model.skipNext(taskID) } }
                    Button("Stop repeating", role: .destructive) { set(nil) }
                }
                Button("Custom…") { custom = true }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $custom) {
                RepeatSheet(model: model, taskID: taskID) { custom = false }
            }
    }

    private func set(_ rule: RepeatRule?) {
        Task { await model.setRepeat(taskID, rule) }
    }
}
