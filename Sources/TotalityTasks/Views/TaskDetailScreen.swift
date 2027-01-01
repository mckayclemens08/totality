import SwiftUI
import TotalityCore
import TotalityUI

/// The personal task screen stays open if the task moves to another list.
struct TaskDetailScreen: View {
    let model: TasksModel
    let taskID: UUID
    let onBack: () -> Void
    @State private var scheduling: ScheduleTarget?

    var body: some View {
        Group {
            if model.phase == .ready, let task = model.tasks.first(where: { $0.id == taskID }) {
                TaskEditor(model: model, task: task, onBack: onBack) { scheduling = $0 }
            } else {
                unavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .background(Backdrop())
        .edgeSwipeBack(onBack)
        .hidesModuleBar(true)
        .onChange(of: model.pendingDelete) { _, pending in
            if pending?.tasks.contains(where: { $0.id == taskID }) == true { onBack() }
        }
        .onChange(of: model.movedToShared) { _, moved in
            if moved.contains(taskID) { onBack() }
        }
        .sheet(item: $scheduling) { target in
            ScheduleSheet(model: model, target: target) { scheduling = nil }
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HeaderButton("Back", systemImage: "chevron.left", action: onBack)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            switch model.phase {
            case .loading:
                ProgressView("Opening task")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                TasksMessage(
                    systemImage: "exclamationmark.triangle",
                    title: "This task couldn’t be opened",
                    detail: "Go back and try opening it again."
                )
            case .ready:
                TasksMessage(
                    systemImage: "checklist",
                    title: "This task is unavailable",
                    detail: "Go back to see the tasks you can open on this device."
                )
            }
        }
    }
}

/// The personal task editor saves the fields changed here alongside any changes from sync.
struct TaskEditor: View {
    let model: TasksModel
    let task: TaskItem
    let onBack: () -> Void
    let onSchedule: (ScheduleTarget) -> Void
    let scrolls: Bool
    @State private var draft: TaskItem
    @State private var base: TaskItem
    @State private var newItem = ""
    @State private var newTag = ""
    @State private var editingRepeat = false
    @State private var editingReminders = false
    @State private var showsTags = false
    @State private var showsNotes = false
    @State private var showsSteps = false
    @State private var addingLink = false
    @State private var choosingPriority = false
    @State private var changingCompletion = false
    @State private var chatShare: ShareRequest?
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case title, notes, item(UUID), newItem, newTag }
    /// How long after typing stops a change is saved.
    static let saveDelay = Duration.milliseconds(500)

    init(
        model: TasksModel, task: TaskItem, scrolls: Bool = true,
        onBack: @escaping () -> Void, onSchedule: @escaping (ScheduleTarget) -> Void
    ) {
        self.model = model
        self.task = task
        self.scrolls = scrolls
        self.onBack = onBack
        self.onSchedule = onSchedule
        _draft = State(initialValue: task)
        _base = State(initialValue: task)
    }

    var body: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                header {
                    if showsTags {
                        scroll.scrollTo(Focus.newTag, anchor: .bottom)
                    } else {
                        showsTags = true
                    }
                }
                if scrolls {
                    ScrollView { paddedDetail }
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: showsTags) {
                            if showsTags { scroll.scrollTo(Focus.newTag, anchor: .bottom) }
                        }
                } else {
                    paddedDetail
                }
            }
        }
        // Edits to the draft save together after a short pause.
        .task(id: draft) {
            guard draft != base else { return }
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            await save()
        }
        .onChange(of: task) { _, new in
            // Something else changed it, like a tick on the tile or a sync: take it in, keeping what's typed.
            guard new != base else { return }
            let typed = draft
            let typedSince = base
            base = new
            draft = new.applying(typed, since: typedSince, at: new.updatedAt)
        }
        .onDisappear { Task { await save() } }
        .sheet(isPresented: $editingRepeat) {
            RepeatSheet(model: model, taskID: task.id) { editingRepeat = false }
        }
        .confirmationDialog("Priority", isPresented: $choosingPriority, titleVisibility: .visible) {
            ForEach(TaskItem.Priority.allCases, id: \.self) { priority in
                Button(priority.name) { draft.priority = priority }
            }
        }
        .chatShareSheet(item: $chatShare)
        .sheet(isPresented: $editingReminders) {
            RemindersSheet(model: model, taskID: task.id) { editingReminders = false }
        }
    }

    private func header(onEditTags: @escaping () -> Void) -> some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back", systemImage: "chevron.left", action: onBack)
            Spacer()
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Schedule", systemImage: "calendar") {
                    onSchedule(ScheduleTarget(id: task.id, kind: .when))
                }
                Picker("Priority", selection: $draft.priority) {
                    ForEach(TaskItem.Priority.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.menu)
                Button("Edit tags", systemImage: "number", action: onEditTags)
                if chatSharePresenter != nil {
                    Button("Send in a chat", systemImage: "bubble.left") { chatShare = draft.messageShare(in: model.calendar) }
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    Task {
                        // What was just typed is kept, so Undo brings it back too.
                        await save()
                        await model.delete(tasks: [task.id])
                    }
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    private var paddedDetail: some View {
        detail
            .padding(Space.s4)
            .padding(.bottom, model.lastCompleted != nil || model.pendingDelete != nil ? Space.s8 : 0)
    }

    private var detail: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Metric.tileGap) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                TickBox(
                    isDone: task.isCompleted, title: draft.displayTitle,
                    diameter: Space.s6, tint: TaskTint.of(task), action: toggleCompletion
                )
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Space.s3 }
                .disabled(changingCompletion)
                TextField("New task", text: $draft.title, prompt: .prompt("New task"), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Typeface.display)
                    .foregroundStyle(theme.textPrimary.color)
                    .focused($focus, equals: .title)
                    .accessibilityLabel("Task title")
                    .accessibilityAddTraits(.isHeader)
            }
            if draft.priority != .none {
                GlassChip("\(draft.priority.name) priority")
            }
            facts
            if draft.hasNotes || showsNotes { notes }
            if !draft.checklist.isEmpty || showsSteps { checklist }
            if task.repeatRule != nil {
                RepeatCard(model: model, task: task) { editingRepeat = true }
            }
            if let source = task.source {
                SourceCard(model: model, task: task, source: source)
            }
            LinkedCard(model: model, task: task, adding: $addingLink)
            if showsTags || !draft.tags.isEmpty {
                GlassGroup {
                    SectionLabel("Tags")
                        .padding(.vertical, Space.s2)
                    tags
                }
                .id(Focus.newTag)
            }
            extras
        }
    }

    /// What isn't filled in yet, one tap from being added.
    private var extras: some View {
        FlowRow {
            if !draft.hasNotes, !showsNotes {
                HeaderPill("Notes", systemImage: "text.alignleft") { showsNotes = true; focus = .notes }
            }
            if draft.checklist.isEmpty, !showsSteps {
                HeaderPill("Steps", systemImage: "checklist") { showsSteps = true; focus = .newItem }
            }
            HeaderPill("Tag", systemImage: "number") { showsTags = true }
            HeaderPill("Priority", systemImage: "flag") { choosingPriority = true }
            if model.linkSearch != nil, task.links.count < TaskItem.linkLimit {
                HeaderPill("Link", systemImage: "link") { addingLink = true }
            }
            PillMenu("Repeat", systemImage: "repeat") {
                RepeatMenuItems(model: model, taskID: task.id) { editingRepeat = true }
            }
            .menuOrder(.fixed)
            if task.deadline == nil {
                HeaderPill("Deadline", systemImage: "calendar.badge.exclamationmark") {
                    onSchedule(ScheduleTarget(id: task.id, kind: .deadline))
                }
            }
            if task.reminders.isEmpty {
                HeaderPill("Remind me", systemImage: "bell") { editingReminders = true }
            }
        }
    }

    /// When, what will remind, and which list.
    private var facts: some View {
        let calendar = model.calendar
        let theme = Theme.current
        return GlassGroup {
            fact(dayText, detail: draft.time.map { TaskText.time($0, in: calendar) } ?? "Any time", systemImage: "calendar", icon: theme.blue.color) {
                onSchedule(ScheduleTarget(id: task.id, kind: .when))
            }
            if let deadline = task.deadline {
                let near = !task.isCompleted && TaskRules.deadlineIsNear(task, today: model.today, in: calendar)
                fact(TaskText.deadline(deadline, today: model.today, in: calendar), detail: deadlineText,
                     systemImage: "flag", tint: near ? theme.danger.color : nil) {
                    onSchedule(ScheduleTarget(id: task.id, kind: .deadline))
                }
            }
            if !task.reminders.isEmpty {
                fact(reminderText, detail: nil, systemImage: remindsByPlace ? "mappin.and.ellipse" : "bell",
                     icon: remindsByPlace ? theme.ringWarm.color : theme.gold.color) { editingReminders = true }
            }
            fact(model.list(task.listID)?.displayName ?? (task.place == .inbox ? "Inbox" : "No list"), detail: nil, systemImage: "folder", icon: theme.gold.color) {
                onSchedule(ScheduleTarget(id: task.id, kind: .move))
            }
        }
    }

    private var remindsByPlace: Bool {
        if case .place? = task.reminders.first?.kind { true } else { false }
    }

    private var dayText: String {
        if let day = task.when {
            return TaskText.day(day, today: model.today, in: model.calendar) + (task.isEvening ? " evening" : "")
        }
        return task.place == .someday ? "Someday" : "No day"
    }

    private func fact(_ title: String, detail: String?, systemImage: String, tint: Color? = nil, icon: Color? = nil, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.callout)
                    .foregroundStyle(tint ?? icon ?? theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(title).font(Typeface.tileRow).foregroundStyle(tint ?? theme.textPrimary.color)
                    if let detail {
                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: Space.s2)
                Image(systemName: "chevron.right")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
    }

    private var deadlineText: String {
        guard let deadline = task.deadline else { return "No deadline" }
        let calendar = model.calendar
        let date = TaskText.heading(deadline, today: model.today, in: calendar)
        return date + (task.deadlineTime.map { " · " + TaskText.time($0, in: calendar) } ?? "")
    }

    private var reminderText: String {
        guard !task.reminders.isEmpty else { return "No reminders" }
        if model.reminderAccess.isPaused(task) { return "Reminders paused" }
        if task.reminders.count == 1, let reminder = task.reminders.first {
            let (_, description, _) = RemindersSheet.describe(reminder, task: task, model: model)
            return description
        }
        return "\(task.reminders.count) reminders"
    }

    private var notes: some View {
        let theme = Theme.current
        return GlassGroup {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionLabel("Notes")
                if focus == .notes || !draft.hasNotes {
                    // `@` mentions: shown short while typing, saved as links (see MentionEditor).
                    MentionEditor(text: $draft.notes, active: focus == .notes) { notes in
                        TextField("Notes", text: notes, prompt: Text("Add notes").foregroundStyle(theme.textSecondary.color), axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                            .focused($focus, equals: .notes)
                            .lineLimit(1...12)
                    }
                } else {
                    // Markdown, shown as it reads, mentions as links. Tapping goes back to the words as typed.
                    Text(Self.markdown(MentionText.markdownLinked(draft.notes)))
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                        .tint(theme.accent.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { focus = .notes }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Edit notes")
                        .accessibilityAction { focus = .notes }
                }
            }
            .padding(.vertical, Space.s1)
        }
    }

    @discardableResult
    private func save() async -> Bool {
        guard draft != base else { return true }
        guard let saved = await model.commit(draft, since: base) else { return false }
        base = saved
        if draft != saved, focus == nil { draft = saved }
        return true
    }

    private func toggleCompletion() {
        guard !changingCompletion else { return }
        changingCompletion = true
        Task {
            defer { changingCompletion = false }
            guard await save() else { return }
            focus = nil
            await model.toggle(task.id)
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        ((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)).underliningLinks()
    }

    private var checklist: some View {
        let theme = Theme.current
        return GlassGroup {
            SectionLabel(draft.checklist.isEmpty ? "Steps" : "Steps · \(draft.checklistDone) of \(draft.checklist.count)")
                .padding(.vertical, Space.s1)
            ForEach($draft.checklist) { $item in
                HStack(spacing: Space.s2) {
                    TickBox(isDone: item.isDone, title: item.title, diameter: Space.s5) { item.isDone.toggle() }
                    TextField("Step", text: $item.title, prompt: .prompt("Step"), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Typeface.tileRow)
                        .foregroundStyle(item.isDone ? theme.textSecondary.color : theme.textPrimary.color)
                        .strikethrough(item.isDone)
                        .focused($focus, equals: .item(item.id))
                    Button {
                        draft.checklist.removeAll { $0.id == item.id }
                    } label: {
                        Image(systemName: "xmark")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedIcon()
                            .frame(width: Space.s6, height: Space.s6)
                            .touchTarget()
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Remove step \(item.title)")
                }
                .frame(minHeight: Metric.headerButton)
            }
            HStack(spacing: Space.s2) {
                Image(systemName: "plus")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)
                TextField("Add a step", text: $newItem, prompt: Text("Add a step").foregroundStyle(theme.textSecondary.color))
                    .textFieldStyle(.plain)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
                    .focused($focus, equals: .newItem)
                    .onSubmit {
                        let title = newItem.trimmingCharacters(in: .whitespaces)
                        guard !title.isEmpty else { return }
                        draft.checklist.append(.init(title: title))
                        newItem = ""
                        focus = .newItem
                    }
            }
            .frame(minHeight: Metric.headerButton)
        }
    }

    private var tags: some View {
        let theme = Theme.current
        return FlowRow {
            ForEach(draft.tags, id: \.self) { tag in
                Button {
                    draft.tags.removeAll { $0 == tag }
                } label: {
                    HStack(spacing: Space.s1) {
                        Text("#" + tag)
                        Image(systemName: "xmark").font(Typeface.micro)
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s1)
                    .neumorphic(.subtle, in: Capsule())
                }
                .buttonStyle(TextPress())
                .accessibilityLabel("Remove tag \(tag)")
            }
            HStack(spacing: Space.s1) {
                Image(systemName: "number")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                TextField("Add tag", text: $newTag, prompt: .prompt("Add tag"))
                    .font(Typeface.callout.weight(.regular))
                    .focused($focus, equals: .newTag)
                    .frame(minWidth: Space.s8)
                    .fixedSize()
                    .onSubmit {
                        let tag = newTag.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
                        if !tag.isEmpty, !draft.tags.contains(tag) { draft.tags.append(tag) }
                        newTag = ""
                    }
            }
            .raisedField()
        }
    }
}

/// The optional time, added and cleared in place.
struct TaskTimeControl: View {
    @Binding var time: TaskTime?
    let calendar: Calendar

    var body: some View {
        if let time {
            HStack(spacing: 0) {
                Image(systemName: "clock")
                    .foregroundStyle(Theme.current.blue.color)
                    .frame(width: Space.s5)
                    .fixedIcon()
                    .accessibilityHidden(true)
                    .padding(.trailing, Space.s3)
                Text("Time")
                    .font(Typeface.tileRow)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .accessibilityHidden(true)
                Spacer(minLength: Space.s3)
                DateTimeField("Time", selection: Binding(
                    get: { TaskDay(year: 2026, month: 1, day: 15).date(at: time, in: calendar) },
                    set: { self.time = TaskTime($0, in: calendar) }
                ), displayedComponents: .hourAndMinute)
                .hidingLabel()
                .font(Typeface.caption)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                Button {
                    self.time = nil
                } label: {
                    Image(systemName: "xmark").font(Typeface.micro)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .fixedIcon()
                        .frame(width: Space.s5, height: Space.s5)
                        .touchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove time")
            }
        } else {
            Button {
                time = TaskTime(hour: 9)
            } label: {
                SettingsRow("Time", value: "Any time", systemImage: "clock", iconColor: Theme.current.blue.color, hasChevron: false)
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Time")
            .accessibilityValue("Any time")
            .accessibilityAddTraits(.isButton)
        }
    }
}
