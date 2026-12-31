import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Tasks' small Home card (HOME-17, HOME-06).
public struct TasksHomeCopy: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let title: String
        public let isDone: Bool
        public let target: NotificationTarget?

        public init(id: UUID, title: String, isDone: Bool, target: NotificationTarget?) {
            self.id = id
            self.title = title
            self.isDone = isDone
            self.target = target
        }

        public func owned(by owner: String?) -> Row {
            Row(id: id, title: title, isDone: isDone, target: target?.owned(by: owner))
        }
    }

    public let done: Int
    public let planned: Int
    public let rows: [Row]

    public init(done: Int, planned: Int, rows: [Row]) {
        self.done = done
        self.planned = planned
        self.rows = rows
    }

    public func owned(by owner: String?) -> TasksHomeCopy {
        TasksHomeCopy(done: done, planned: planned, rows: rows.map { $0.owned(by: owner) })
    }
}

/// Shared small Tasks card used by both live `TasksHomeTile` and saved `SavedTasksHomeTile`.
struct TasksSmallCard: View {
    let done: Int
    let planned: Int
    let rows: [TasksHomeCopy.Row]
    let onToggle: ((UUID) -> Void)?
    let onOpenRow: ((TasksHomeCopy.Row) -> Void)?

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                TileHeader("Tasks", systemImage: "checklist")
                if planned > 0 {
                    Text("\(done) of \(planned)")
                        .font(Typeface.tileName)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if rows.isEmpty {
                Spacer(minLength: 0)
                TileCalm("Nothing planned today")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        TasksCardRow(
                            row: row,
                            ringColor: Self.taskColor(index: index, theme: theme),
                            onToggle: onToggle.map { toggle in { toggle(row.id) } },
                            onOpen: onOpenRow.map { open in { open(row) } }
                        )
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func taskColor(index: Int, theme: Theme) -> Color {
        switch index % 4 {
        case 0: theme.teal.color
        case 1: theme.gold.color
        case 2: theme.clay.color
        default: theme.plum.color
        }
    }
}

private struct TasksCardRow: View {
    let row: TasksHomeCopy.Row
    let ringColor: Color
    let onToggle: (() -> Void)?
    let onOpen: (() -> Void)?

    var body: some View {
        let theme = Theme.current
        let check = ZStack {
            Circle()
                .fill(row.isDone ? ringColor : .clear)
            Circle()
                .strokeBorder(ringColor, lineWidth: Space.s1 / 2)
            if row.isDone {
                Image(systemName: "checkmark")
                    .font(Typeface.micro.weight(.bold))
                    .foregroundStyle(theme.bg.color)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Space.s4 + Space.s1 / 2, height: Space.s4 + Space.s1 / 2)
        HStack(spacing: 0) {
            if let onToggle {
                check
                    .padding(.horizontal, Space.s2 + Space.s1 / 2)
                    .frame(minHeight: Space.s5 + Space.s1 / 2)
                    .contentShape(Rectangle())
                    .tileLink(row.isDone ? "Mark \(row.title) as not done" : "Complete \(row.title)", action: onToggle)
                    .padding(.leading, -(Space.s2 + Space.s1 / 2))
            } else {
                check
                    .padding(.trailing, Space.s2 + Space.s1 / 2)
            }
            let label = Text(row.title)
                .font(Typeface.tileRow)
                .foregroundStyle(row.isDone ? theme.textSecondary.color : theme.textPrimary.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: Space.s5 + Space.s1 / 2)
            if let onOpen {
                label.tileLink(row.title, action: onOpen)
            } else {
                label
            }
        }
        .frame(minHeight: Space.s5 + Space.s1 / 2)
    }
}

/// Saved Tasks Home tile rendering the exact live card layout with completion state and direct row navigation.
public struct SavedTasksHomeTile: View {
    private let copy: TasksHomeCopy
    private let owner: String
    private let onOpenTarget: @MainActor (NotificationTarget) -> Void

    public init(
        copy: TasksHomeCopy,
        owner: String,
        onOpenTarget: @escaping @MainActor (NotificationTarget) -> Void
    ) {
        self.copy = copy
        self.owner = owner
        self.onOpenTarget = onOpenTarget
    }

    public var body: some View {
        TasksSmallCard(
            done: copy.done,
            planned: copy.planned,
            rows: copy.rows,
            onToggle: nil,
            onOpenRow: { row in
                guard let target = row.target?.owned(by: owner) else { return }
                onOpenTarget(target)
            }
        )
        .tilePadding()
    }
}

extension TasksModel {
    public var homeCopy: TasksHomeCopy? {
        guard phase == .ready else { return nil }
        let shown = homeTasks
        let rows = shown.map { task in
            TasksHomeCopy.Row(
                id: task.id,
                title: task.displayTitle,
                isDone: isDone(task.id),
                target: NotificationTarget(module: .tasks, kind: "task", item: task.id.uuidString)
            )
        }
        return TasksHomeCopy(done: progress.done, planned: progress.planned, rows: rows)
    }
}

/// Tasks' home tile at each size (redesign, 2026-11-17). Small is today's ring, centred, and the next
/// task. Medium puts the ring beside today's first few tasks. Large has a smaller ring with how many are
/// left, as many tasks as fit, and an Add a task button that opens quick add over the home page. The
/// ticks work on the tile.
public struct TasksHomeTile: View {
    private static let mostRows = 8

    private let model: TasksModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void
    private let onQuickAdd: @MainActor () -> Void

    /// `onOpen` brings Tasks up after a task has been asked for. `onQuickAdd` shows quick add over the home page.
    public init(
        model: TasksModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {},
        onQuickAdd: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
        self.onQuickAdd = onQuickAdd
    }

    public var body: some View {
        Group {
            switch size {
            case .small: small
            case .medium: medium
            case .large: large
            }
        }
        .tilePadding()
        .motion(Motion.smooth, value: model.progress)
        .sensoryFeedback(.success, trigger: model.completions)
    }

    private var todays: [TaskItem] {
        model.tasks(in: .today)
    }

    /// Today's first task not done yet.
    private var next: TaskItem? {
        todays.first { !model.isDone($0.id) }
    }

    private func openToday() {
        if let first = todays.first { model.requestedTask = first.id }
        onOpen()
    }

    private func ring(diameter: CGFloat, caption: String?) -> some View {
        let theme = Theme.current
        let progress = model.progress
        return TotalityUI.ProgressRing(progress: progress.fraction, diameter: diameter) {
            VStack(spacing: 0) {
                Text("\(progress.done)/\(progress.planned)")
                    .font(size == .large ? Typeface.headline : Typeface.title)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .contentTransition(.numericText())
                if let caption {
                    Text(caption)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .tileLink(progress.spoken) { openToday() }
    }

    // MARK: Small (approved mockup, 2026-12-26: "Tasks" + "1 of 4", four list-colored circular ticks)

    private var small: some View {
        let progress = model.progress
        let rows = model.homeTasks.map { task in
            TasksHomeCopy.Row(
                id: task.id,
                title: task.displayTitle,
                isDone: model.isDone(task.id),
                target: NotificationTarget(module: .tasks, kind: "task", item: task.id.uuidString)
            )
        }
        return TasksSmallCard(
            done: progress.done,
            planned: progress.planned,
            rows: rows,
            onToggle: { id in Task { await model.toggle(id) } },
            onOpenRow: { row in if model.requestHomeTask(row.id) { onOpen() } }
        )
    }

    // MARK: Medium

    private var medium: some View {
        HStack(spacing: Space.s4) {
            if !model.progress.isEmpty {
                ring(diameter: Space.s8 + Space.s6, caption: "done today")
            }
            VStack(alignment: .leading, spacing: Metric.tileItemGap) {
                TileHeader("Tasks · Today", systemImage: "checklist")
                lines(3)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Large

    private var large: some View {
        let theme = Theme.current
        let left = todays.filter { !model.isDone($0.id) }
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                if !model.progress.isEmpty {
                    ring(diameter: Space.s8 + Space.s3, caption: nil)
                }
                VStack(alignment: .leading, spacing: 0) {
                    TileHeader("Tasks · Today", systemImage: "checklist")
                    Text(left.isEmpty ? "All done today" : "\(left.count) left today")
                        .font(Typeface.title)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.top, Space.s1)
                    if let footnote {
                        Text(footnote.text)
                            .font(Typeface.tileDetail)
                            .foregroundStyle(footnote.isUrgent ? theme.danger.color : theme.textSecondary.color)
                            .lineLimit(1)
                    }
                }
            }
            lines(Self.mostRows)
                .frame(maxHeight: .infinity, alignment: .top)
            addButton
        }
    }

    /// Overdue first, then when the next one is due.
    private var footnote: (text: String, isUrgent: Bool)? {
        let overdue = model.overdue
        if overdue > 0 { return (overdue == 1 ? "1 overdue" : "\(overdue) overdue", true) }
        if let time = next?.time { return ("Next at \(TaskText.time(time, in: model.calendar))", false) }
        if let deadline = model.nextDeadline, let date = deadline.deadline {
            return ("\(deadline.displayTitle) · \(TaskText.deadlinePhrase(date, today: model.today, in: model.calendar))",
                    TaskRules.deadlineIsNear(deadline, today: model.today, in: model.calendar))
        }
        return nil
    }

    /// A plain raised button, never a field or a "type here" prompt: a tile holds no text input.
    private var addButton: some View {
        let theme = Theme.current
        return Label("Add a task", systemImage: "plus")
            .font(Typeface.callout.weight(.semibold))
            .foregroundStyle(theme.accent.color)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2 + Space.s1 / 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .tileLink("Add a task") { onQuickAdd() }
    }

    /// Today's tasks, as many as fit up to `limit`.
    @ViewBuilder private func lines(_ limit: Int) -> some View {
        let shown = Array(todays.prefix(limit))
        if shown.isEmpty {
            TileCalm("Nothing planned today")
        } else {
            TileList(shown, spacing: Metric.tileItemGap, sparseDetail: "Nothing else planned today") { task in
                TileTaskLine(model: model, task: task, onOpen: onOpen)
            }
            .motion(Motion.smooth, value: shown.map(\.id))
        }
    }
}

/// One compact task row for Home's small Tasks tile with a list-colored 18pt circular tick.
private struct HomeTaskRow: View {
    let model: TasksModel
    let task: TaskItem
    let ringColor: Color
    let onOpen: @MainActor () -> Void

    var body: some View {
        let theme = Theme.current
        let isDone = model.isDone(task.id)
        HStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(isDone ? ringColor : .clear)
                Circle()
                    .strokeBorder(ringColor, lineWidth: Space.s1 / 2)
                if isDone {
                    Image(systemName: "checkmark")
                        .font(Typeface.micro.weight(.bold))
                        .foregroundStyle(theme.bg.color)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: Space.s4 + Space.s1 / 2, height: Space.s4 + Space.s1 / 2)
            .padding(.horizontal, Space.s2 + Space.s1 / 2)
            .frame(minHeight: Space.s5 + Space.s1 / 2)
            .contentShape(Rectangle())
            .tileLink(isDone ? "Mark \(task.displayTitle) as not done" : "Complete \(task.displayTitle)") {
                Task { await model.toggle(task.id) }
            }
            .padding(.leading, -(Space.s2 + Space.s1 / 2))
            Text(task.displayTitle)
                .font(Typeface.tileRow)
                .foregroundStyle(isDone ? theme.textSecondary.color : theme.textPrimary.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: Space.s5 + Space.s1 / 2)
                .tileLink(task.displayTitle) {
                    if model.requestHomeTask(task.id) { onOpen() }
                }
        }
        .frame(minHeight: Space.s5 + Space.s1 / 2)
    }
}

/// One of today's tasks on the tile: the tick works right there, and the title opens it in Tasks.
private struct TileTaskLine: View {
    let model: TasksModel
    let task: TaskItem
    let onOpen: @MainActor () -> Void

    var body: some View {
        let theme = Theme.current
        let isDone = model.isDone(task.id)
        HStack(spacing: Space.s2) {
            TickMark(isDone: isDone, diameter: Space.s4 + Space.s1 / 2, tint: TaskTint.of(task))
                .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                .contentShape(Rectangle())
                .tileLink(isDone ? "Mark \(task.displayTitle) as not done" : "Complete \(task.displayTitle)") {
                    Task { await model.toggle(task.id) }
                }
            Text(task.displayTitle)
                .font(Typeface.tileRow)
                .strikethrough(isDone)
                .foregroundStyle(isDone ? theme.textSecondary.color : theme.textPrimary.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tileLink(task.displayTitle) {
                    model.requestedTask = task.id
                    onOpen()
                }
            if let time = task.time, !isDone {
                Text(TaskText.time(time, in: model.calendar))
                    .font(Typeface.micro.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.accent.color)
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s1 / 2)
                    .background(theme.highlight.color, in: RoundedRectangle(cornerRadius: Radius.sm / 2, style: .continuous))
            }
        }
    }
}
