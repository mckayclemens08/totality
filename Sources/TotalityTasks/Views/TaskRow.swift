import SwiftUI
import TotalityCore
import TotalityUI

/// One task as a raised card: its title and one quiet line. Tapping opens the task.
struct TaskRow: View {
    let model: TasksModel
    let task: TaskItem
    let bucket: TaskBucket
    var isExpanded = false
    let onTap: () -> Void
    var onSchedule: (ScheduleTarget) -> Void = { _ in }
    /// Off inside the task's own project or area, where its name would only repeat the title.
    var showsList = true
    /// On where the page itself doesn't say which day, such as a project.
    var showsDay = false
    /// False inside a list, where the rows share one glass card.
    var hasOwnCard = true
    @Environment(\.taskSelection) private var selection

    private var isSelecting: Bool { selection?.isOn ?? false }

    var body: some View {
        if isExpanded && !isSelecting {
            TaskEditor(model: model, task: task, scrolls: false, onBack: onTap, onSchedule: onSchedule)
        } else {
            let isDone = model.isDone(task.id)
            // The tick and the title sit on the title's first line, however tall the row grows.
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                if isSelecting {
                    Button { selection?.toggle(task.id) } label: {
                        SelectionMark(isOn: selection?.ids.contains(task.id) ?? false)
                    }.buttonStyle(.plain).accessibilityLabel("Select \(task.displayTitle)")
                        .frame(width: Space.s6, height: Space.s6)
                        .onFirstLine()
                } else {
                    TickBox(isDone: isDone, title: task.displayTitle, tint: TaskTint.of(task)) {
                        Task { await model.toggle(task.id) }
                    }
                    .onFirstLine()
                }
                summary(isDone: isDone)
            }
            // The tick's own touch area is a little wider than its ring. A shared card already has its margins.
            .padding(.leading, hasOwnCard ? Space.s3 : -Space.s1)
            .padding(.trailing, hasOwnCard ? Space.s4 : 0)
            .background {
                if hasOwnCard {
                    Color.clear.neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }
            }
        }
    }

    private func summary(isDone: Bool) -> some View {
        let theme = Theme.current
        return HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(task.displayTitle)
                    .font(Typeface.body.weight(.medium))
                    .strikethrough(isDone && !isSelecting)
                    .foregroundStyle(isDone && !isSelecting ? theme.textSecondary.color : theme.textPrimary.color)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if !isSelecting, let line = quietLine {
                    line
                        .font(Typeface.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.s2)
            if !isSelecting {
            if task.repeatRule != nil {
                Image(systemName: "repeat")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.accent.color)
                    .accessibilityLabel("Repeats")
            }
            if !task.reminders.isEmpty, !isDone {
                let paused = model.reminderAccess.isPaused(task)
                Image(systemName: paused ? "bell.slash" : "bell")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(paused ? "Reminder can't ring" : "Has a reminder")
            }
            if task.hasNotes {
                Image(systemName: "note.text")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel("Has notes")
            }
            if task.priority != .none {
                PriorityMarker(priority: task.priority)
            }
            if !task.checklist.isEmpty { Image(systemName: "checklist").accessibilityLabel("Checklist") }
            }
        }
        .padding(.vertical, Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if let selection, isSelecting { selection.toggle(task.id) } else { onTap() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelecting && (selection?.ids.contains(task.id) ?? false) ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isSelecting ? "Selects the task" : "Opens the task")
        .accessibilityAction(named: "Select several") {
            if let selection, !isSelecting { selection.start(with: task.id) }
        }
    }

    /// The quiet line, with a near deadline in muted red.
    private var quietLine: Text? {
        let theme = Theme.current
        if bucket == .logbook, !showsDay, let date = task.completedAt {
            return Text(TaskText.day(TaskDay(date, in: model.calendar), today: model.today, in: model.calendar))
                .foregroundColor(theme.textSecondary.color)
        }
        if bucket == .today && !showsDay {
            if let waiting = model.waitingLine(for: task) { return Text(waiting).foregroundColor(theme.textSecondary.color) }
            if let rule = task.repeatRule { return Text(rule.summary(in: model.calendar)).foregroundColor(theme.textSecondary.color) }
            if !task.checklist.isEmpty {
                return Text("\(task.checklistDone) of \(task.checklist.count) steps").foregroundColor(theme.textSecondary.color)
            }
            for reminder in task.reminders {
                if case .place(let place) = reminder.kind {
                    return Text(place.name + (place.onArrival ? ", when I get there" : ", when I leave")).foregroundColor(theme.textSecondary.color)
                }
            }
        }
        let listName = showsList ? model.list(task.listID)?.displayName : nil
        guard let line = [listName, model.quietLine(for: task, in: showsDay && bucket != .logbook ? .anytime : bucket)].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty
        else { return nil }
        let isNear = TaskRules.deadlineIsNear(task, today: model.today, in: model.calendar)
        let parts = line.components(separatedBy: " · ")
        var text = Text("")
        for (index, part) in parts.enumerated() {
            let isDeadline = part.hasPrefix("Due") || part.hasPrefix("Overdue")
            let piece = Text(part).foregroundColor(isDeadline && isNear ? theme.danger.color : theme.textSecondary.color)
            text = index == 0 ? piece : text + Text(" · ").foregroundColor(theme.textSecondary.color) + piece
        }
        return text
    }
}

/// Priority, shown quietly: one to three small marks.
struct PriorityMarker: View {
    let priority: TaskItem.Priority

    var body: some View {
        Text(String(repeating: "!", count: priority.rawValue))
            .font(Typeface.caption.weight(.bold))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityLabel("\(priority.name) priority")
    }
}

/// Which of a task's dates the scheduling sheet is setting.
struct ScheduleTarget: Identifiable, Equatable {
    enum Kind { case when, deadline, move, remind }

    let id: UUID
    let kind: Kind
    /// More tasks picked with it, to plan all at once.
    var others: [UUID] = []

    var ids: [UUID] { [id] + others }
}

/// Lays chips out in rows, wrapping as they run out of room.
struct FlowRow: Layout {
    var spacing: CGFloat = Space.s2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// The round mark that shows a task is picked while several are being chosen.
struct SelectionMark: View {
    let isOn: Bool

    var body: some View {
        let theme = Theme.current
        Image(systemName: "checkmark")
            .font(Typeface.micro.weight(.bold))
            .foregroundStyle(theme.accentOn.color)
            .opacity(isOn ? 1 : 0)
            .fixedIcon()
            .frame(width: Metric.choiceMark, height: Metric.choiceMark)
            .background { if isOn { Circle().fill(theme.accent.color) } }
            .neumorphic(.subtle, in: Circle())
            // A row that isn't picked still shows where to tap.
            .overlay { if !isOn { Circle().strokeBorder(theme.textTertiary.color, lineWidth: 1.5) } }
            .motion(Motion.snappy, value: isOn)
            .accessibilityHidden(true)
    }
}


/// The color of a task's circle: its priority when it has one, else its list's, so a list keeps one color.
enum TaskTint {
    /// Teal is left out: it is the color of done.
    static func of(priority: TaskItem.Priority, listID: UUID?, theme: Theme = .current) -> ColorToken {
        switch priority {
        case .high: return theme.clay
        case .medium: return theme.gold
        case .low: return theme.blue
        case .none:
            guard let listID else { return theme.blue }
            let colors = [theme.plum, theme.blue, theme.pine, theme.gold, theme.clay]
            let sum = listID.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            return colors[sum % colors.count]
        }
    }

    static func of(_ task: TaskItem) -> ColorToken { of(priority: task.priority, listID: task.listID) }
}
