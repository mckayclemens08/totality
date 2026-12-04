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
    /// False inside a list, where the rows share one glass card.
    var hasOwnCard = true
    @Environment(\.taskSelection) private var selection

    private var isSelecting: Bool { selection?.isOn ?? false }

    var body: some View {
        if isExpanded && !isSelecting {
            TaskEditor(model: model, task: task, scrolls: false, onBack: onTap, onSchedule: onSchedule)
        } else {
            let isDone = model.isDone(task.id)
            HStack(alignment: .top, spacing: Space.s2) {
                if isSelecting {
                    SelectionMark(isOn: selection?.ids.contains(task.id) ?? false)
                        .frame(width: Space.s6, height: Space.s6)
                        .padding(.top, Space.s2)
                } else {
                    TickBox(isDone: isDone, title: task.displayTitle) {
                        Task { await model.toggle(task.id) }
                    }
                    .padding(.top, Space.s2)
                }
                summary(isDone: isDone)
            }
            .padding(.leading, Space.s1)
            .padding(.trailing, Space.s4)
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
                    .font(Typeface.body)
                    .foregroundStyle(isDone && bucket != .logbook ? theme.textSecondary.color : theme.textPrimary.color)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                if let line = quietLine {
                    line
                        .font(Typeface.caption)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Space.s2)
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
            if !isSelecting, !isDone, bucket != .logbook, let selection {
                DragGrip(id: task.id, title: task.displayTitle, selection: selection)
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
        let listName = showsList ? model.list(task.listID)?.displayName : nil
        guard let line = [listName, model.quietLine(for: task, in: bucket)].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty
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
    enum Kind { case when, deadline }

    let id: UUID
    let kind: Kind
    /// More tasks picked with it, to plan all at once.
    var others: [UUID] = []

    var ids: [UUID] { [id] + others }
}

/// A small soft button in the editor.
struct Chip: View {
    let systemImage: String
    let text: String
    var isWarning = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChipLabel(systemImage: systemImage, text: text, isWarning: isWarning)
        }
        .buttonStyle(.plain)
    }
}

struct ChipLabel: View {
    let systemImage: String
    let text: String
    var isWarning = false

    var body: some View {
        let theme = Theme.current
        // An explicit row, kept to its own size: a Label inside a menu or a flow row can lose its text and
        // stretch into a tall empty pill.
        HStack(spacing: Space.s1) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(1)
        }
        .font(Typeface.caption)
        .foregroundStyle(isWarning ? theme.danger.color : theme.textSecondary.color)
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .fixedSize()
        .neumorphic(.subtle, in: Capsule())
        .contentShape(Capsule())
    }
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
            .frame(width: Metric.choiceMark, height: Metric.choiceMark)
            .background { if isOn { Circle().fill(theme.accent.color) } }
            .neumorphic(.subtle, in: Circle())
            .motion(Motion.snappy, value: isOn)
            .accessibilityHidden(true)
    }
}

/// The dotted handle a task is dragged by. Picking it up brings up the tray of lists to drop on.
struct DragGrip: View {
    let id: UUID
    let title: String
    let selection: TaskSelection

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textTertiary.color)
            .frame(width: Space.s6, height: Space.s6)
            .contentShape(Rectangle())
            .onDrag {
                selection.dragging = id
                return NSItemProvider(object: id.uuidString as NSString)
            }
            .accessibilityLabel("Move \(title)")
            .accessibilityHint("Drag onto a list, or above another task")
    }
}
