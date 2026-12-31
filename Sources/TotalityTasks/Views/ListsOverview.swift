import SwiftUI
import TotalityCore
import TotalityUI

enum TaskOverview: String {
    case projects = "Projects", smart = "Smart lists", shared = "Shared lists"
}

struct ListsOverview: View {
    let model: TasksModel
    let overview: TaskOverview
    @State private var archived = false
    let onList: (UUID) -> Void
    let onNew: (TaskList.Kind) -> Void
    var shared: SharedListsModel? = nil
    var onShared: (String) -> Void = { _ in }
    /// The built-in Waiting list (step 4).
    var onWaiting: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s3) {
                RefreshStatusLine(model.refresher)
                switch overview {
                case .shared:
                    if let shared {
                        SharedListsSection(shared: shared, onOpen: onShared)
                        if shared.lists.isEmpty && shared.invites.isEmpty {
                            EmptyCard("No shared lists", systemImage: "person.2") {
                                HeaderPill("New project") { onNew(.project) }
                            }
                        }
                    }
                case .smart: smartLists
                case .projects:
                    if archived {
                        HeaderPill("All projects") { archived = false }
                        groupHeading("Finished and parked")
                        projectCard(model.finishedProjects)
                    } else {
                        areasAndProjects
                        Button { archived = true } label: {
                            HStack {
                                Label("Finished and parked", systemImage: "checkmark")
                                Spacer()
                                Text(model.finishedProjects.count.formatted())
                            }.itemCard()
                        }.buttonStyle(SoftPress())
                    }
                }
            }
            .padding(.horizontal, Space.s4)
            .clearsBottomBar()
        }
        .pullsToRefresh(with: model.refresher)
    }

    private func groupHeading(_ title: String, trailing: String? = nil) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            SectionLabel(title)
            if let trailing { Text(trailing).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
        }
        .padding(.top, Space.s4)
    }

    @ViewBuilder private var smartLists: some View {
        let all = model.smartLists
        let pinned = all.filter(\.isPinned)
        let others = all.filter { !$0.isPinned }
        groupHeading("Smart lists", trailing: pinned.isEmpty ? nil : "Pinned")
        VStack(spacing: 0) {
            waitingRow
            if all.isEmpty {
                Button { onNew(.smart) } label: {
                    HStack(spacing: Space.s3) {
                        rowIcon("plus")
                        Text("New smart list")
                            .font(Typeface.body)
                            .foregroundStyle(Theme.current.textPrimary.color)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s2 + Space.s1 / 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
            }
            ForEach(pinned + others) { list in
                smartRow(list)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    /// One width for every row's icon, so the names beside them line up.
    private func rowIcon(_ name: String, isPinned: Bool = false) -> some View {
        Image(systemName: name)
            .font(Typeface.callout)
            .foregroundStyle(isPinned ? Theme.current.accent.color : Theme.current.textSecondary.color)
            .frame(minWidth: Space.s5)
            .accessibilityHidden(true)
    }

    /// Waiting for a reply: built in, always first (decision 1).
    private var waitingRow: some View {
        let theme = Theme.current
        let count = model.waitingList.open.count
        return Button(action: onWaiting) {
            HStack(spacing: Space.s3) {
                rowIcon("hourglass")
                Text("Waiting")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: Space.s2)
                if count > 0 {
                    Text("\(count)")
                        .font(Typeface.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.vertical, Space.s2 + Space.s1 / 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(count > 0 ? "Waiting for a reply, \(count == 1 ? "1 task" : "\(count) tasks")" : "Waiting for a reply")
    }

    private func smartRow(_ list: TaskList) -> some View {
        let theme = Theme.current
        let count = model.tasks(matching: list.rules ?? SmartRules()).count
        return Button { onList(list.id) } label: {
            HStack(spacing: Space.s3) {
                rowIcon("line.3.horizontal.decrease", isPinned: list.isPinned)
                Text(list.displayName)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: Space.s2)
                Text("\(count)")
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(.vertical, Space.s2 + Space.s1 / 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(list.displayName), \(count == 1 ? "1 task" : "\(count) tasks")")
    }

    @ViewBuilder private var areasAndProjects: some View {
        let areas = model.areas
        let unfiled = model.projects(in: nil)

        if areas.isEmpty, unfiled.isEmpty {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
                : AnyLayout(HStackLayout(spacing: Space.s2))
            layout {
                HeaderPill("New area", systemImage: "square.stack") { onNew(.area) }
                HeaderPill("New project", systemImage: "circle") { onNew(.project) }
            }
        }
        ForEach(areas) { area in
            areaCard(area)
        }
        if !unfiled.isEmpty {
            projectCard(unfiled)
        }
    }

    @ViewBuilder private func areaCard(_ area: TaskList) -> some View {
        let loose = model.looseTasks(in: area).count
        let projects = model.projects(in: area.id, status: nil).filter { $0.status != .finished }
        Button { onList(area.id) } label: {
            HStack(spacing: Space.s2) {
                SectionLabel(area.displayName)
                Spacer()
                if loose > 0 {
                    Text("\(loose) loose")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
            }
            .padding(.top, Space.s2)
            .touchTarget()
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(loose > 0 ? "\(area.displayName), area, \(loose) loose tasks" : "\(area.displayName), area")
        if !projects.isEmpty { projectCard(projects) }
    }

    private func projectCard(_ projects: [TaskList]) -> some View {
        GlassGroup {
            ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                if index > 0 { Divider() }
                projectRow(project)
            }
        }
    }

    private func projectRow(_ project: TaskList) -> some View {
        let theme = Theme.current
        let progress = model.projectProgress(of: project)
        let isNear = project.deadline.map { model.today.days(to: $0, in: model.calendar) <= TaskRules.deadlineNear } ?? false
        return Button { onList(project.id) } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: "folder").foregroundStyle(project.status == .someday ? theme.clay.color : project.deadline != nil ? theme.gold.color : theme.teal.color)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(project.displayName).font(Typeface.body)
                    let due = project.deadline.map { "Due " + TaskText.day($0, today: model.today, in: model.calendar) + " · " } ?? ""
                    Text(project.status == .active ? due + "\(progress.total - progress.done) left" : project.status == .someday ? "Parked" : "Finished")
                        .font(Typeface.caption)
                        .foregroundStyle(isNear ? theme.danger.color : theme.textSecondary.color)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(theme.textSecondary.color)
            }
            .padding(.vertical, Space.s2)
            .padding(.leading, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(project.displayName), project, \(progress.done) of \(progress.total) done")
    }
}
