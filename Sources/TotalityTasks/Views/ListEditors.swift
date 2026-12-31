import SwiftUI
import TotalityCore
import TotalityUI

/// Makes an area or a project. A project can sit in an area and have a deadline.
struct NewListSheet: View {
    let model: TasksModel
    let kind: TaskList.Kind
    var area: UUID?
    /// The new list's ID, or nil when cancelled.
    let onDone: (UUID?) -> Void
    @State private var name = ""
    @State private var chosenArea: UUID?
    @State private var hasDeadline = false
    @State private var deadline = Date()
    @FocusState private var focused: Bool

    var body: some View {
        let theme = Theme.current
        SheetFrame(
            title: kind == .area ? "New area" : "New project", confirm: "Create", canConfirm: !trimmed.isEmpty,
            hasChanges: !name.isEmpty || chosenArea != area || hasDeadline,
            onCancel: { onDone(nil) }, onConfirm: make
        ) {
            SectionLabel("Name")
            TextField("Name", text: $name, prompt: .prompt(kind == .area ? "School" : "Hegel paper"))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(make)
                .raisedField()
            if kind == .project {
                if !model.areas.isEmpty {
                    PickerRow("Area", selection: $chosenArea) {
                        Text("No area").tag(UUID?.none)
                        ForEach(model.areas) { Text($0.displayName).tag(Optional($0.id)) }
                    }
                    .padding(.horizontal, Space.s4)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    Toggle("Deadline", isOn: $hasDeadline)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    if hasDeadline {
                        DateTimeField("Deadline", selection: $deadline, displayedComponents: .date)
                            .look(.month)
                            .environment(\.calendar, model.calendar)
                            .environment(\.timeZone, model.calendar.timeZone)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .motion(Motion.snappy, value: hasDeadline)
            }
        }
        .onAppear {
            chosenArea = area
            focused = true
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func make() {
        guard !trimmed.isEmpty else { return }
        let day = hasDeadline ? TaskDay(deadline, in: model.calendar) : nil
        Task {
            let made = await model.addList(name: trimmed, kind: kind, area: chosenArea, deadline: day)
            onDone(made?.id)
        }
    }
}

/// Sets or clears a project's deadline.
struct DeadlineSheet: View {
    let model: TasksModel
    let project: TaskList
    let onDone: () -> Void
    @State private var day = Date()

    var body: some View {
        let theme = Theme.current
        SheetFrame(title: "Deadline", confirm: "Save", canConfirm: true, onCancel: onDone) {
            let chosen = TaskDay(day, in: model.calendar)
            Task {
                await model.changeList(project.id) { $0.deadline = chosen }
                onDone()
            }
        } content: {
            DateTimeField("Deadline", selection: $day, displayedComponents: .date)
                .look(.month)
                .environment(\.calendar, model.calendar)
                .environment(\.timeZone, model.calendar.timeZone)
                .padding(Space.s4)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            if project.deadline != nil {
                HeaderPill("Remove deadline", expands: true, isDestructive: true) {
                    Task {
                        await model.changeList(project.id) { $0.deadline = nil }
                        onDone()
                    }
                }
            }
        }
        .onAppear {
            day = (project.deadline ?? model.today).start(in: model.calendar).addingTimeInterval(12 * 3600)
        }
    }
}

/// Builds a smart list: a name, one all/any switch, flat rules (no nested groups, owner 2026-11-18), a
/// live preview of what it finds, and whether it's pinned to Lists.
struct SmartListEditor: View {
    let model: TasksModel
    /// The list being edited, or nil for a new one.
    var existing: TaskList?
    let onDone: () -> Void
    @State private var name = ""
    @State private var rules = SmartRules()
    @State private var isPinned = true
    @State private var typingTagFor: UUID?
    @State private var typedTag = ""

    private static let dayChoices: [Int?] = [-1, 0, 1, 3, 7, 14, 30, nil]

    var body: some View {
        let theme = Theme.current
        let found = model.tasks(matching: rules)
        SheetFrame(
            title: "Smart list", confirm: "Save", canConfirm: !trimmed.isEmpty,
            hasChanges: hasChanges, onCancel: onDone, onConfirm: save
        ) {
            SectionLabel("Name")
            TextField("Due this week, School", text: $name, prompt: .prompt("Due this week, School"))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .raisedField()
            HStack(spacing: Space.s2) {
                Text("Match")
                ForEach(SmartRules.Match.allCases, id: \.self) { match in
                    FilterPill(match == .all ? "All of these" : "Any of these", isSelected: rules.match == match) {
                        withMotion(Motion.snappy) { rules.match = match }
                    }
                    .accessibilityLabel("Match \(match.rawValue) rules")
                }
                Text("of these rules")
            }
            .font(Typeface.callout.weight(.regular))
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            VStack(spacing: Space.s3) {
                ForEach($rules.rules) { $rule in
                    ruleRow($rule)
                }
                PillMenu("Add a rule", systemImage: "plus") {
                    ForEach(SmartRule.Kind.pickable, id: \.self) { kind in
                        Button(kind.name) { withMotion(Motion.snappy) { rules.rules.append(starter(kind)) } }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            preview(found)
            Toggle("Pin to Lists", isOn: $isPinned)
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .alert("Tag", isPresented: Binding(get: { typingTagFor != nil }, set: { if !$0 { typingTagFor = nil } })) {
            TextField("thesis", text: $typedTag)
            Button("Cancel", role: .cancel) { typingTagFor = nil }
            Button("Use") {
                if let id = typingTagFor, let index = rules.rules.firstIndex(where: { $0.id == id }) {
                    rules.rules[index].tag = typedTag.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
                }
                typingTagFor = nil
            }
        }
        .onAppear {
            guard let existing else { return }
            name = existing.name
            rules = existing.rules ?? SmartRules()
            isPinned = existing.isPinned
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasChanges: Bool {
        name != (existing?.name ?? "") || rules != (existing?.rules ?? SmartRules()) ||
            isPinned != (existing?.isPinned ?? true)
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        Task {
            if let existing {
                await model.changeList(existing.id) { list in
                    list.name = trimmed
                    list.rules = rules
                    list.isPinned = isPinned
                }
            } else {
                await model.addList(name: trimmed, kind: .smart, rules: rules, isPinned: isPinned)
            }
            onDone()
        }
    }

    /// A new rule with a sensible first value, so it does something at once.
    private func starter(_ kind: SmartRule.Kind) -> SmartRule {
        switch kind {
        case .tag: SmartRule(kind: .tag, tag: model.allTags.first)
        case .area: SmartRule(kind: .area, listID: model.areas.first?.id)
        case .project: SmartRule(kind: .project, listID: model.lists.first { $0.kind == .project }?.id)
        case .priority: SmartRule(kind: .priority, priority: .high)
        case .when: SmartRule(kind: .when, days: 0)
        case .deadline: SmartRule(kind: .deadline, days: 7)
        case .hasNote, .unknown: SmartRule(kind: kind)
        }
    }

    private func ruleRow(_ rule: Binding<SmartRule>) -> some View {
        let theme = Theme.current
        let value = rule.wrappedValue
        return HStack(spacing: Space.s2) {
            Text(value.kind.name)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Menu {
                switch value.kind {
                case .when, .deadline:
                    ForEach(Self.dayChoices, id: \.self) { days in
                        Button(daysName(days)) { rule.wrappedValue.days = days }
                    }
                default:
                    Button(value.kind == .hasNote ? "yes" : "is") { rule.wrappedValue.isNegated = false }
                    Button(value.kind == .hasNote ? "no" : "is not") { rule.wrappedValue.isNegated = true }
                }
            } label: {
                Text(operatorName(value))
                    .font(Typeface.callout.weight(.regular))
                    .foregroundStyle(theme.textSecondary.color)
            }
            valueMenu(rule)
            Spacer(minLength: 0)
            Button {
                withMotion(Motion.snappy) { rules.rules.removeAll { $0.id == value.id } }
            } label: {
                Image(systemName: "xmark")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
                    .touchTarget()
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("Remove the \(value.kind.name) rule")
        }
        .lineLimit(1)
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    @ViewBuilder private func valueMenu(_ rule: Binding<SmartRule>) -> some View {
        let value = rule.wrappedValue
        switch value.kind {
        case .tag:
            Menu {
                ForEach(model.allTags, id: \.self) { tag in Button(tag) { rule.wrappedValue.tag = tag } }
                Button("Type a tag…") {
                    typedTag = value.tag ?? ""
                    typingTagFor = value.id
                }
            } label: { GlassChip(value.tag.map { $0.isEmpty ? "Choose" : $0 } ?? "Choose", isSelected: true) }
        case .area, .project:
            let choices = value.kind == .area ? model.areas : model.lists.filter { $0.kind == .project }
            Menu {
                ForEach(choices) { list in Button(list.displayName) { rule.wrappedValue.listID = list.id } }
            } label: { GlassChip(model.list(value.listID)?.displayName ?? "Choose", isSelected: true) }
        case .priority:
            Menu {
                ForEach(TaskItem.Priority.allCases, id: \.self) { priority in
                    Button(priority.name) { rule.wrappedValue.priority = priority }
                }
            } label: { GlassChip(value.priority?.name ?? "Choose", isSelected: true) }
        case .when, .deadline, .hasNote, .unknown:
            EmptyView()
        }
    }

    private func operatorName(_ rule: SmartRule) -> String {
        switch rule.kind {
        case .when, .deadline: daysName(rule.days)
        case .hasNote: rule.isNegated ? "no" : "yes"
        default: rule.isNegated ? "is not" : "is"
        }
    }

    private func daysName(_ days: Int?) -> String {
        switch days {
        case -1: "before today"
        case nil: "is set"
        case 0: "is today or earlier"
        case 1: "is within 1 day"
        case let days?: "is within \(days) days"
        }
    }

    private func preview(_ found: [TaskItem]) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s2) {
                Text("Preview").font(Typeface.callout)
                Spacer()
                Text(found.count == 1 ? "1 task" : "\(found.count) tasks").font(Typeface.caption)
            }
            .foregroundStyle(theme.textSecondary.color)
            .padding(.bottom, Space.s1)
            if found.isEmpty {
                Text(rules.rules.isEmpty ? "No rules yet" : "Nothing matches yet.")
                    .font(Typeface.callout.weight(.regular))
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s2)
            }
            ForEach(found.prefix(3)) { task in
                HStack(spacing: Space.s3) {
                    TickMark(isDone: false)
                    Text(task.displayTitle)
                        .font(Typeface.callout.weight(.regular))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let deadline = task.deadline {
                        let near = TaskRules.deadlineIsNear(task, today: model.today, in: model.calendar)
                        Text(TaskText.day(deadline, today: model.today, in: model.calendar))
                            .font(Typeface.caption)
                            .foregroundStyle(near ? theme.danger.color : theme.textSecondary.color)
                    }
                }
                .padding(.vertical, Space.s2)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// Every place a task can go, for Move and the drag tray: the fixed lists, then projects and areas.
struct DestinationChoice: Identifiable, Hashable {
    let destination: TaskDestination
    let name: String
    let systemImage: String

    var id: TaskDestination { destination }

    @MainActor
    static func all(in model: TasksModel) -> [DestinationChoice] {
        var choices: [DestinationChoice] = [TaskBucket.inbox, .today, .anytime, .someday].map {
            DestinationChoice(destination: .bucket($0), name: $0.name, systemImage: $0.systemImage)
        }
        let projects = model.lists.filter { $0.kind == .project && $0.status == .active }
        choices += ListRules.ordered(projects).map {
            DestinationChoice(destination: .list($0.id), name: $0.displayName, systemImage: "circle")
        }
        choices += model.areas.map {
            DestinationChoice(destination: .list($0.id), name: $0.displayName, systemImage: "square.stack")
        }
        return choices
    }
}

/// "Move to": tap a list and the tasks go there.
struct MoveSheet: View {
    let model: TasksModel
    let ids: Set<UUID>
    var title = "Move to"
    /// Set by quick add, which only wants to know which list: nothing is moved.
    var onPick: ((TaskDestination) -> Void)?
    let onDone: () -> Void
    @State private var asking: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                GlassGroup {
                    ForEach(DestinationChoice.all(in: model).filter { onPick == nil || $0.destination == .bucket(.inbox) || $0.isList }) { choice in
                        Button {
                            if let onPick {
                                onPick(choice.destination)
                                onDone()
                                return
                            }
                            Task {
                                await model.move(ids, to: choice.destination)
                                onDone()
                            }
                        } label: {
                            SettingsRow(choice.name, systemImage: choice.isList ? "list.bullet" : choice.systemImage, hasChevron: false)
                        }
                        .buttonStyle(SoftPress())
                    }
                    // Quick add only picks among your own lists.
                    if onPick == nil {
                        ForEach(model.shareTargets) { state in
                            Button { asking = state.room } label: {
                                SettingsRow(state.displayName, systemImage: "person.2", hasChevron: false)
                            }
                            .buttonStyle(SoftPress())
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(title, close: "Cancel", onClose: onDone)
            .confirmationDialog(
                "Move to a shared list?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                titleVisibility: .visible, presenting: asking
            ) { room in
                Button("Move") {
                    Task {
                        if await model.moveToShared(ids, room: room) { onDone() }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { room in
                Text(model.sharedMoveQuestion(ids, to: room))
            }
        }
        .tint(Theme.current.accent.color)
    }
}

/// Adds one tag to the picked tasks: one already in use, or a new one.
struct TagSheet: View {
    let model: TasksModel
    let ids: Set<UUID>
    let onDone: () -> Void
    @State private var tag = ""

    var body: some View {
        let theme = Theme.current
        SheetFrame(
            title: "Add a tag", confirm: "Add", canConfirm: !tag.trimmingCharacters(in: .whitespaces).isEmpty,
            hasChanges: !tag.isEmpty, onCancel: onDone
        ) {
            apply(tag)
        } content: {
            TextField("errands", text: $tag, prompt: .prompt("errands"))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { apply(tag) }
                .raisedField()
            if !model.allTags.isEmpty {
                SectionLabel("In use")
                FlowRow {
                    ForEach(model.allTags, id: \.self) { existing in
                        FilterPill(existing, isSelected: false) { apply(existing) }
                    }
                }
            }
        }
    }

    private func apply(_ text: String) {
        Task {
            await model.addTag(text, to: ids)
            onDone()
        }
    }
}
