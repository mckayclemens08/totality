import SwiftUI
import TotalityCore
import TotalityUI

/// One of the person's lists: Inbox, Today, Upcoming, Anytime, Someday or the Logbook.
struct TaskListView: View {
    @Bindable var model: TasksModel
    let bucket: TaskBucket
    @Binding var openTask: UUID?
    @Binding var query: String
    let splitToday: Bool
    let showProgress: Bool
    var ask: [TaskReview] = []
    var cancelReview: (ContentRef) async throws -> Void = { _ in }
    @State private var editingReminders: TaskItem?
    @Environment(\.taskSelection) private var selection
    /// Shared lists, for Assigned to me at the top of Today (step 6).
    var shared: SharedListsModel? = nil
    var onOpenShared: (String, UUID?) -> Void = { _, _ in }
    let onAddToday: () -> Void
    let onSeeUpcoming: () -> Void
    @State private var scheduling: ScheduleTarget?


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
                .labelStyle(.snug)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .plainRow()
            }
            content
            Color.clear
                .frame(height: selection?.isOn == true ? Space.s8 + Space.s5 : Space.s6)
                .plainRow()
        }
        .listStyle(.plain)
        .clearsBottomBar()
        .sheet(item: $editingReminders) { task in
            RemindersSheet(model: model, taskID: task.id) { editingReminders = nil }
        }
        // Clear, over the page's one backdrop: a second one here drew its own seam (2026-12-02).
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .motion(Motion.smooth, value: model.tasks(in: bucket).map(\.id))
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
            if tasks.isEmpty && (!model.refreshFailed || !model.tasks.isEmpty) { EmptyList(bucket: bucket).plainRow() }
            rows(tasks)
        }
    }

    @ViewBuilder private var today: some View {
        let tasks = model.todayRows
        let progress = model.progress
        if selection?.isOn == true {
            EmptyView()
        } else if let shared, shared.assignedToMe.isEmpty {
            SharedListsSection(shared: shared) { onOpenShared($0, nil) }.plainRow()
        } else if let shared {
            ForEach(shared.invites) { InviteCard(shared: shared, invite: $0).plainRow() }
            AssignedToMeSection(shared: shared, model: model, onOpen: { onOpenShared($0, $1) })
                .padding(.bottom, Space.s3)
                .plainRow()
        }
        if tasks.isEmpty && (!model.refreshFailed || !model.tasks.isEmpty) {
            let hasUnreadable = model.unreadable > 0
            let hasShared = shared?.assignedToMe.isEmpty == false
            EmptyCard(
                hasUnreadable || hasShared ? "No other tasks to show today" : "Nothing due today",
                systemImage: hasUnreadable ? "exclamationmark.triangle" : "checkmark",
                detail: hasUnreadable ? "Some tasks couldn’t be opened on this device." : nil
            ) {
                HeaderPill("New task", isProminent: true, action: onAddToday)
                HeaderPill("See upcoming", action: onSeeUpcoming)
            }
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s3)
            .plainRow()
            if showProgress { emptyTodayStats.plainRow() }
        }
        let parts = TodayPart.allCases.filter { part in tasks.contains { TaskRules.part(of: $0) == part } }
        if splitToday && selection?.isOn != true {
            ForEach(parts) { part in
                HStack {
                    if let title = part.name {
                        Text(title.replacingOccurrences(of: "This ", with: "").capitalized)
                            .font(Typeface.title).accessibilityAddTraits(.isHeader)
                    }
                    Spacer()
                    if part == parts.first && showProgress { ring(progress) }
                }.padding(.vertical, Space.s2).plainRow()
                rows(tasks.filter { TaskRules.part(of: $0) == part })
            }
        } else {
            if showProgress && !progress.isEmpty && selection?.isOn != true { ring(progress).plainRow() }
            rows(tasks)
        }
        // Nothing done and nothing due would read "0 of 0", so the tile waits for something to count.
        if showProgress && model.weekTally.of > 0 && selection?.isOn != true {
            WeekTile(byDay: model.doneByDay, tally: model.weekTally)
                .padding(.top, Space.s4)
                .plainRow()
        }
    }

    private func ring(_ progress: TodayProgress) -> some View {
        HStack(spacing: Space.s2) {
            TotalityUI.ProgressRing(progress: progress.fraction, diameter: Space.s6)
            Text(progress.count).font(Typeface.caption)
        }.accessibilityElement(children: .ignore).accessibilityLabel(progress.spoken)
    }

    private var emptyTodayStats: some View {
        let upcoming = TaskStateTotals.upcomingWeek(from: model.tasks, today: model.today, in: model.calendar)
        let done = TaskStateTotals.doneToday(from: model.tasks, today: model.today, in: model.calendar)
        return SideBySide {
            StatTile("Upcoming", value: upcoming.formatted(), detail: "Next 7 days")
            StatTile("Done today", value: done.formatted(), detail: done == 0 ? "No tasks completed yet" : "Tasks completed")
        }
    }

    @ViewBuilder private var upcoming: some View {
        let days = model.upcoming
        let later = model.later
        let reminders = model.tasks.filter { !$0.isCompleted && !$0.reminders.isEmpty }
        if days.allSatisfy(\.isEmpty), later.isEmpty, reminders.isEmpty, ask.isEmpty {
            EmptyList(bucket: .upcoming).plainRow()
        }
        // What a tapped alert was about comes first.
        reviewRows(ask.filter(\.isHighlighted), "From your alert")
        reviews(.needsReview, "Needs review")
        ForEach(days.filter { !$0.isEmpty }) { day in
            SectionHeading(text: TaskText.day(day.day, today: model.today, in: model.calendar))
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
        if !reminders.isEmpty {
            SectionHeading(text: "Reminders you set").plainRow()
            ForEach(Array(reminders.enumerated()), id: \.element.id) { index, task in
                Button { editingReminders = task } label: {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "bell").foregroundStyle(Theme.current.gold.color)
                        VStack(alignment: .leading) {
                            Text(task.displayTitle)
                            if let next = task.reminders.compactMap({ $0.fireDate(for: task, in: model.calendar) }).min() {
                                Text(next.formatted(date: .abbreviated, time: .shortened)).font(Typeface.caption)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.padding(.vertical, Space.s3)
                }.buttonStyle(.plain).glassGroupRow(GlassGroupPosition(index: index, count: reminders.count))
            }
        }
        reviews(.planned, "Ask will do")
        reviews(.outcome, "Replies")
    }

    private func reviews(_ state: TaskReview.State, _ heading: String) -> some View {
        reviewRows(ask.filter { $0.state == state && !$0.isHighlighted }, heading)
    }

    @ViewBuilder private func reviewRows(_ shown: [TaskReview], _ heading: String) -> some View {
        if !shown.isEmpty {
            SectionHeading(text: heading).plainRow()
            ForEach(shown) { review in
                HStack {
                    Image(systemName: "sparkles").foregroundStyle(Theme.current.plum.color)
                    VStack(alignment: .leading) {
                        Text(review.ref.preview.title)
                        Text(review.date.formatted(date: .abbreviated, time: .shortened)
                             + (review.detail.isEmpty ? "" : " · " + review.detail)).font(Typeface.caption)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let open = review.open {
                        HeaderPill("Review", action: open)
                    } else if review.state == .planned {
                        HeaderPill("Cancel") {
                            Task {
                                do { try await cancelReview(review.ref) }
                                catch { model.notice = "Couldn’t cancel that schedule. Try again." }
                            }
                        }
                    }
                }
                .itemCard()
                .overlay {
                    if review.isHighlighted {
                        RoundedRectangle(cornerRadius: Radius.tile).stroke(Theme.current.accent.color, lineWidth: 2)
                    }
                }
                .plainRow()
            }
        }
    }

    @ViewBuilder private var logbook: some View {
        let days = model.logbook(matching: query)
        SearchBox("Search finished tasks", text: $query)
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s2)
            .plainRow()
        if showProgress {
            Text("\(model.weekTally.done) done this week").font(Typeface.headline).itemCard().plainRow()
        }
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
        rows(days.flatMap(\.tasks))
    }

    private func rows(_ tasks: [TaskItem]) -> some View {
        TaskRows(model: model, tasks: tasks, bucket: bucket, openTask: $openTask, scheduling: $scheduling)
    }
}

/// Tasks as rows of one glass card in a list: tap to open the task, swipe right to complete or left to delete,
/// long press to pick several, and drag by the handle onto a list or above another task.
struct TaskRows: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: TasksModel
    let tasks: [TaskItem]
    /// The list they're shown in. Nil works it out for each task, as in a project.
    var bucket: TaskBucket?
    @Binding var openTask: UUID?
    @Binding var scheduling: ScheduleTarget?
    var showsList = true
    @Environment(\.taskSelection) private var selection

    var body: some View {
        ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
            TaskRow(
                model: model, task: task, bucket: bucket ?? TaskRules.bucket(of: task, today: model.today),
                onTap: { openTask = task.id },
                showsList: showsList, showsDay: bucket == nil, hasOwnCard: false
            )
            .taskDrag(task.id, selection: selection, enabled: bucket != .logbook)
            .dropsTask(above: task, in: tasks, model: model, selection: selection, project: !showsList)
            // A long press opens this menu, and holding and moving drags instead, as everywhere on iOS.
            .contextMenu {
                if let selection, !selection.isOn {
                    AskTotalityMenuButton(context: AIAskContext(
                        id: task.id.uuidString, module: .tasks
                    ))
                    Button("When", systemImage: "calendar") { scheduling = ScheduleTarget(id: task.id, kind: .when) }
                    Button("Move to a list", systemImage: "folder") { scheduling = ScheduleTarget(id: task.id, kind: .move) }
                    Button("Remind me", systemImage: "bell") { scheduling = ScheduleTarget(id: task.id, kind: .remind) }
                    Button("Select", systemImage: "checkmark") {
                        withMotion(Motion.snappy) { selection.start(with: task.id) }
                    }
                    Button(model.isDone(task.id) ? "Reopen" : "Complete", systemImage: "checkmark") {
                        Task { await model.toggle(task.id) }
                    }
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
            .transition(.asymmetric(
                insertion: .opacity,
                removal: reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity)
            ))
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    Task { await model.toggle(task.id) }
                } label: {
                    Label(model.isDone(task.id) ? "Reopen" : "Complete", systemImage: "checkmark")
                }
                .tint(Theme.current.success.color)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    Task { await model.delete(tasks: [task.id]) }
                }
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
            .foregroundStyle(isQuiet ? theme.textTertiary.color : theme.textSecondary.color)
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
            Capsule().fill(theme.teal.color).frame(width: Space.s1)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(event.title).font(Typeface.body.weight(.medium))
                Text(when).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
        }
        .padding(Space.s2)
        .background(theme.chip.color, in: RoundedRectangle(cornerRadius: Radius.sm))
        .padding(.bottom, Space.s3)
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
        // The canvas's empty board: a glass card, serif title.
        EmptyCard(bucket.emptyTitle, systemImage: bucket.systemImage)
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
        HStack(alignment: .center, spacing: Space.s2) {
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


/// Something Ask has for later, shown in Upcoming.
public struct TaskReview: Identifiable {
    public enum State: Sendable { case needsReview, planned, outcome }

    public let ref: ContentRef
    public let date: Date
    public let state: State
    public let detail: String
    /// The one a tapped alert was about.
    public let isHighlighted: Bool
    /// Opens the card that waits for a yes, for one that needs review.
    public let open: (@MainActor () -> Void)?
    public var id: UUID { ref.id }

    public init(ref: ContentRef, date: Date, state: State = .planned, detail: String = "",
                isHighlighted: Bool = false, open: (@MainActor () -> Void)? = nil) {
        self.ref = ref
        self.date = date
        self.state = state
        self.detail = detail
        self.isHighlighted = isHighlighted
        self.open = open
    }
}
