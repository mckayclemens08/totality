import SwiftUI
import TotalityCore
import TotalityUI

extension TaskList.Kind: Identifiable {
    public var id: String { rawValue }
}

/// What the selection bar opens.
enum SelectionSheet: String, Identifiable {
    case move, date, tag
    var id: String { rawValue }
}

/// The accent round +, as the label of a menu.
struct AddMark: View {
    var body: some View {
        let theme = Theme.current
        Image(systemName: "plus")
            .font(Typeface.title.weight(.semibold))
            .foregroundStyle(theme.accentOn.color)
            .fixedIcon()
            .frame(width: Metric.addButton, height: Metric.addButton)
            .background(Circle().fill(theme.accent.color))
            .neumorphic(.raised, in: Circle())
            .contentShape(Circle())
    }
}

/// Over the screen's header while several are picked: Cancel, Select all and how many.
struct SelectionHeader: View {
    let selection: TaskSelection
    let visible: [UUID]
    let onTag: () -> Void

    var body: some View {
        let allPicked = !visible.isEmpty && Set(visible).isSubset(of: selection.ids)
        PageBar(onBack: selection.end) {
            PageBarTitle("\(selection.ids.count) selected")
        } trailing: {
            HeaderMenu("Selection", systemImage: "ellipsis") {
                Button("Select all") { selection.selectAll(visible) }.disabled(allPicked)
                Button("Select none") { selection.selectAll([]) }
                Button("Tag", action: onTag).disabled(selection.ids.isEmpty)
            }
            HeaderButton("Done", systemImage: "checkmark") { selection.end() }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s3)
        .frame(maxWidth: .infinity)
        .background(Backdrop())
    }
}

/// Along the bottom while several are picked: When, Move, Tag, Done and Delete, in words where they fit.
struct SelectionBar: View {
    let model: TasksModel
    let selection: TaskSelection
    @Binding var sheet: SelectionSheet?

    var body: some View {
        let none = selection.ids.isEmpty
        ViewThatFits(in: .horizontal) {
            pills(iconsOnly: false)
            pills(iconsOnly: true)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .disabled(none)
        .opacity(none ? Motion.pressOpacity : 1)
    }

    private func pills(iconsOnly: Bool) -> some View {
        HStack(spacing: Space.s2) {
            pill("When", "calendar", iconsOnly) { sheet = .date }
            pill("Move", "folder", iconsOnly) { sheet = .move }
            pill("Tag", "number", iconsOnly) { sheet = .tag }
            pill("Done", "checkmark", iconsOnly) {
                let ids = selection.ids
                selection.end()
                Task { await model.complete(ids) }
            }
            pill("Delete", "trash", iconsOnly, isDestructive: true) {
                let ids = selection.ids
                selection.end()
                Task { await model.delete(tasks: ids) }
            }
        }
    }

    private func pill(_ title: String, _ systemImage: String, _ iconOnly: Bool, isDestructive: Bool = false,
                      action: @escaping () -> Void) -> some View {
        HeaderPill(title, systemImage: iconOnly ? systemImage : nil, iconOnly: iconOnly, isDestructive: isDestructive,
                   primaryText: true, action: action)
            .frame(maxWidth: .infinity)
    }
}

/// Up from the bottom while a task is dragged: the lists to drop it on (owner, 2026-11-18).
struct DragTray: View {
    let model: TasksModel
    let selection: TaskSelection

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text("Drop on a list to move it")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                Spacer()
                Button {
                    selection.dragging = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedIcon()
                        .frame(width: Space.s6, height: Space.s6)
                        .touchTarget()
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Close the tray")
            }
            .padding(.horizontal, Space.s1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s3) {
                    ForEach(DestinationChoice.all(in: model)) { choice in
                        TrayTarget(model: model, selection: selection, choice: choice)
                    }
                }
                .padding(Space.s2)
            }
            .padding(.horizontal, -Space.s2)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s3)
        .padding(.bottom, Space.s2)
        .background {
            Color.clear
                .neumorphic(.raised, in: UnevenRoundedRectangle(topLeadingRadius: Radius.lg, topTrailingRadius: Radius.lg, style: .continuous))
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

/// One list in the drag tray. It fills with the accent while a task hovers over it.
private struct TrayTarget: View {
    let model: TasksModel
    let selection: TaskSelection
    let choice: DestinationChoice
    @State private var isTargeted = false

    var body: some View {
        let theme = Theme.current
        Label(choice.name, systemImage: choice.systemImage)
            .font(Typeface.callout)
            .foregroundStyle(isTargeted ? theme.accentOn.color : theme.textPrimary.color)
            .lineLimit(1)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2 + Space.s1 / 2)
            .background { if isTargeted { Capsule().fill(theme.accent.color) } }
            .neumorphic(isTargeted ? .flat : .subtle, in: Capsule())
            .scaleEffect(isTargeted ? 1.05 : 1)
            .motion(Motion.snappy, value: isTargeted)
            .dropDestination(for: String.self) { items, _ in
                guard let id = items.first.flatMap(UUID.init(uuidString:)), id == selection.dragging else { return false }
                selection.dragging = nil
                Task { await model.move([id], to: choice.destination) }
                return true
            } isTargeted: { on in
                isTargeted = on
                if on { selection.tick() }
            }
            .accessibilityLabel("Move to \(choice.name)")
    }
}
