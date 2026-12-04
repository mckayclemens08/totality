import SwiftUI
import TotalityCore
import TotalityUI

/// One of the person's lists: Inbox, Today, Upcoming, Anytime, Someday or the Logbook.
struct TaskListView: View {
    @Bindable var model: TasksModel
    let bucket: TaskBucket
    @Binding var expanded: UUID?
    /// Shared lists, for Assigned to me at the top of Today (step 6).
    var shared: SharedListsModel? = nil
    var onOpenShared: (String, UUID) -> Void = { _, _ in }
    let onAddToday: () -> Void
    let onSeeUpcoming: () -> Void
    // Set from the Today options menu in the header.
    @AppStorage("tasks.splitToday") private var splitToday = false
    @State private var scheduling: ScheduleTarget?
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        List {
            RefreshStatusLine(model.refresher)
                .plainRow()
            if model.unreadable > 0 {
                Label(
                    model.unreadable == 1 ? "1 task can't be opened with this device's key." : "\(model.unreadable) tasks can't be opened with this device's key.",
                    systemImage: "lock.trianglebadge.exclamationmark"
                )
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .plainRow()
            }
            content
            Color.clear
                .frame(height: Space.s6)
                .plainRow()
        }
        .listStyle(.plain)
        // Clear, over the page's one backdrop: a second one here drew its own seam (2026-12-02).
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .motion(Motion.smooth, value: model.tasks(in: bucket).map(\.id))
        .motion(Motion.smooth, value: expanded)
        .pullsToRefresh(with: model.refresher)
        .sheet(item: $scheduling) { target in
            ScheduleSheet(model: model, target: target) { scheduling = nil }
        }
    }

    @ViewBuilder private var content: some View {
        switch bucket {
        case .today: today
        case .upcoming: upcoming
        case .logbook: logbook
        default:
            let tasks = model.tasks(in: bucket)
            if tasks.isEmpty { EmptyList(bucket: bucket).plainRow() }
            rows(tasks)
        }
    }

    @ViewBuilder private var today: some View {
        let tasks = model.tasks(in: .today)
        let progress = model.progress
        if let shared, !shared.assignedToMe.isEmpty {
            AssignedToMeSection(shared: shared, model: model, onOpen: onOpenShared)
                .padding(.bottom, Space.s3)
                .plainRow()
        }
        if tasks.isEmpty {
            let hasUnreadable = model.unreadable > 0
            let hasShared = shared?.assignedToMe.isEmpty == false
            EmptyCard(
                hasUnreadable || hasShared ? "No other tasks to show today" : "Nothing due today",
                systemImage: hasUnreadable ? "exclamationmark.triangle" : "checkmark",
                detail: hasUnreadable ? "Some tasks couldn’t be opened on this device." : hasShared ? nil : "You’re all caught up."
            ) {
                HeaderPill("Add a task", isProminent: true, action: onAddToday)
                HeaderPill("See upcoming", action: onSeeUpcoming)
            }
            .padding(.top, Space.s6 + Space.s2)
            .padding(.bottom, Space.s3)
            .plainRow()
            emptyTodayStats.plainRow()
        }
        if !progress.isEmpty {
            TodayProgressView(progress: progress)
                .padding(.vertical, Space.s3)
                .plainRow()
        }
        if !tasks.isEmpty {
            if splitToday {
                ForEach(TodayPart.allCases) { part in
                    let inPart = tasks.filter { TaskRules.part(of: $0) == part }
                    if !inPart.isEmpty {
                        if let name = part.name { SectionHeading(text: name).plainRow() }
                        rows(inPart)
                    }
                }
            } else {
                rows(tasks)
            }
        }
        // Nothing done and nothing due would read "0 of 0", so the tile waits for something to count.
        if model.weekTally.of > 0 {
            WeekTile(byDay: model.doneByDay, tally: model.weekTally)
                .padding(.top, Space.s4)
                .plainRow()
        }
    }

    private var emptyTodayStats: some View {
        let upcoming = TaskStateTotals.upcomingWeek(from: model.tasks, today: model.today, in: model.calendar)
        let done = TaskStateTotals.doneToday(from: model.tasks, today: model.today, in: model.calendar)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Space.s3))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.s3))
        return layout {
            StatTile("Upcoming", value: upcoming.formatted(), detail: "Next 7 days")
            StatTile("Done today", value: done.formatted(), detail: done == 0 ? "No tasks completed yet" : "Tasks completed")
        }
    }

    @ViewBuilder private var upcoming: some View {
        let days = model.upcoming
        let later = model.later
        if days.allSatisfy(\.isEmpty), later.isEmpty {
            EmptyList(bucket: .upcoming).plainRow()
        }
        ForEach(days) { day in
            SectionHeading(text: TaskText.heading(day.day, today: model.today, in: model.calendar), isQuiet: day.isEmpty)
                .plainRow()
            ForEach(day.events) { event in
                EventLine(event: event, calendar: model.calendar).plainRow()
            }
            rows(day.tasks)
            rows(day.deadlines)
        }
        if !later.isEmpty {
            SectionHeading(text: "Later").plainRow()
            rows(later)
        }
    }

    @ViewBuilder private var logbook: some View {
        let days = model.logbook(matching: query)
        SearchBox("Search the Logbook", text: $query)
            .padding(.bottom, Space.s2)
            .plainRow()
        if days.isEmpty {
            if query.isEmpty {
                EmptyList(bucket: .logbook).plainRow()
            } else {
                Text("Nothing done matches “\(query)”.")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .padding(.vertical, Space.s5)
                    .plainRow()
            }
        }
        ForEach(days) { day in
            SectionHeading(text: TaskText.heading(day.day, today: model.today, in: model.calendar)).plainRow()
            rows(day.tasks)
        }
    }

    private func rows(_ tasks: [TaskItem]) -> some View {
        TaskRows(model: model, tasks: tasks, bucket: bucket, expanded: $expanded, scheduling: $scheduling)
    }
}

/// Tasks as rows of one glass card in a list: tap to open in place, swipe right to complete or left to schedule,
/// long press to pick several, and drag by the handle onto a list or above another task.
struct TaskRows: View {
    let model: TasksModel
    let tasks: [TaskItem]
    /// The list they're shown in. Nil works it out for each task, as in a project.
    var bucket: TaskBucket?
    @Binding var expanded: UUID?
    @Binding var scheduling: ScheduleTarget?
    var showsList = true
    @Environment(\.taskSelection) private var selection

    var body: some View {
        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
            TaskRow(
                model: model, task: task, bucket: bucket ?? TaskRules.bucket(of: task, today: model.today),
                isExpanded: expanded == task.id,
                onTap: { expanded = expanded == task.id ? nil : task.id },
                onSchedule: { scheduling = $0 },
                showsList: showsList, hasOwnCard: false
            )
            .dropsTask(above: task, in: tasks, model: model, selection: selection)
            // A long press opens this menu, and holding and moving drags instead, as everywhere on iOS.
            .contextMenu {
                if let selection, !selection.isOn {
                    AskTotalityMenuButton(context: AIAskContext(
                        id: task.id.uuidString,
                        module: .tasks,
                        title: task.title,
                        detail: task.deadline.map { "Due \($0.month)/\($0.day)" }
                            ?? task.when.map { "\($0.month)/\($0.day)" }
                            ?? "Open",
                        body: task.notes
                    ))
                    Button("Select several", systemImage: "checkmark.circle") {
                        withMotion(Motion.snappy) { selection.start(with: task.id) }
                    }
                    Button(model.isDone(task.id) ? "Not done" : "Complete", systemImage: "checkmark") {
                        Task { await model.toggle(task.id) }
                    }
                    Button("Schedule", systemImage: "calendar") { scheduling = ScheduleTarget(id: task.id, kind: .when) }
                    if let draft = model.alarmOffer(for: task) {
                        Button("Set an alarm", systemImage: "alarm") { model.alarmDraft = draft }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task { await model.delete(tasks: [task.id]) }
                    }
                }
            }
            .id(task.id)
            // The tasks share one glass card, as on the canvas (2026-12-02).
            .glassGroupRow(GlassGroupPosition(index: index, count: tasks.count))
            .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .trailing).combined(with: .opacity)))
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    Task { await model.toggle(task.id) }
                } label: {
                    Label(model.isDone(task.id) ? "Not done" : "Complete", systemImage: "checkmark")
                }
                .tint(Theme.current.success.color)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    scheduling = ScheduleTarget(id: task.id, kind: .when)
                } label: {
                    Label("Schedule", systemImage: "calendar")
                }
                .tint(Theme.current.textSecondary.color)
            }
        }
    }
}

/// A day or part of the day, above its tasks.
struct SectionHeading: View {
    let text: String
    var isQuiet = false

    var body: some View {
        let theme = Theme.current
        Text(text)
            .font(Typeface.callout)
            .foregroundStyle(isQuiet ? theme.textSecondary.color : theme.textPrimary.color)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A calendar event, shown faintly above the day's tasks. It can't be ticked: it's the calendar's.
struct EventLine: View {
    let event: AgendaItem
    let calendar: Calendar

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            Capsule()
                .fill(theme.highlightStrong.color)
                .frame(width: Space.s1 - Space.s1 / 4, height: Space.s4)
                .accessibilityHidden(true)
            Text(when)
                .font(Typeface.caption)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            Text(event.title)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.s1 / 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Calendar: \(event.title), \(when)")
    }

    private var when: String {
        guard !event.isAllDay else { return "All day" }
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = calendar.timeZone
        return event.start.formatted(style)
    }
}

/// What a list says when it's empty.
struct EmptyList: View {
    let bucket: TaskBucket

    var body: some View {
        // The canvas's empty board: a glass card, serif title, one calm line.
        EmptyCard(bucket.emptyTitle, systemImage: bucket.systemImage, detail: bucket.emptyDetail)
            .padding(.vertical, Space.s4)
    }
}

extension View {
    /// A list row with no separator or background of its own, so it sits on the surface.
    func plainRow(vertical: CGFloat = 0) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: vertical, leading: Space.s4, bottom: vertical, trailing: Space.s4))
    }
}

/// "Done this week · 18 of 22", with a bar for each of the last seven days, as on the canvas.
struct WeekTile: View {
    let byDay: [Int]
    let tally: (done: Int, of: Int)

    var body: some View {
        let theme = Theme.current
        let most = max(byDay.max() ?? 0, 1)
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("DONE THIS WEEK")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
                Text("\(tally.done) of \(tally.of)")
                    .font(Typeface.headline)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
            }
            Spacer(minLength: Space.s3)
            HStack(alignment: .bottom, spacing: Space.s1) {
                ForEach(Array(byDay.enumerated()), id: \.offset) { _, count in
                    Capsule()
                        .fill(theme.textPrimary.color.opacity(count == 0 ? Glass.chip : 0.5))
                        .frame(width: Space.s2, height: max(Space.s1, Space.s6 * CGFloat(count) / CGFloat(most)))
                }
            }
            .frame(height: Space.s6, alignment: .bottom)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Done this week, \(tally.done) of \(tally.of)")
    }
}
