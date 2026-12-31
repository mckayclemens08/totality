import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// Tasks' screen: Home, the list's big title, a pill for each list, and the list itself (redesign,
/// 2026-11-17). Today opens first, with its progress ring.
public struct TasksHomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isOffline) private var isOffline
    /// Today first, as on the canvas, then the rest in their usual order.
    static let pillOrder: [TaskBucket] = [.today, .inbox, .upcoming, .anytime, .someday, .logbook]

    @Bindable private var model: TasksModel
    /// Shared lists and projects (step 6), where Messages runs.
    private let shared: SharedListsModel?
    @State private var openShared: SharedOpen?
    @State private var sharing: TaskList?
    private let onClose: (() -> Void)?
    @State private var bucket: TaskBucket = .today
    @State private var openTask: UUID?
    @State private var addingTo: TaskBucket?
    /// Every list at once, with areas, projects and smart lists (step 2).
    @State private var showsLists = false
    /// An area, project or smart list, open over the rest.
    @State private var openList: UUID?
    /// The built-in Waiting list, open over the rest (step 4).
    @State private var showsWaiting = false
    @State private var making: TaskList.Kind?
    @State private var selection = TaskSelection()
    @State private var selectionSheet: SelectionSheet?
    @AppStorage("tasks.splitToday") private var splitToday = false

    public init(model: TasksModel, shared: SharedListsModel? = nil, onClose: (() -> Void)? = nil) {
        self.model = model
        self.shared = shared
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        let undoBottom = openTask == nil ? Space.s5 + Metric.addButton : Space.s2
        VStack(spacing: 0) {
            header
            front
        }
        .background(Backdrop())
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.upcoming, ready: model.phase == .ready) { bucket = .upcoming }
        .overlay {
            if let id = openList {
                ListScreen(model: model, listID: id, onBack: closeList, onOpen: { openList = $0 }, openTask: $openTask, onShare: shared?.isAvailable == true ? { startSharing($0) } : nil)
                    .id(id)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .motion(Motion.smooth, value: openList)
        .overlay {
            if showsWaiting {
                WaitingScreen(model: model, onBack: { showsWaiting = false }, openTask: $openTask)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            }
            if let open = openShared, let shared {
                SharedListScreen(shared: shared, model: model, room: open.room, onBack: { openShared = nil }, openTask: open.task)
                    .id(open)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(2)
            }
        }
        .motion(Motion.smooth, value: showsWaiting)
        .motion(Motion.smooth, value: openShared)
        .sheet(item: $sharing) { list in
            if let shared {
                ShareSheet(shared: shared, target: .list(list, model.tasks.filter { $0.listID == list.id })) { room in
                    sharing = nil
                    guard let room else { return }
                    openList = nil
                    openShared = SharedOpen(room: room, task: nil)
                    // The list now lives in its encrypted room; the private copy goes.
                    Task {
                        await model.delete(tasks: [], lists: [list.id])
                        await model.finishPendingDelete()
                    }
                }
            }
        }
        .alert("Shared lists", isPresented: sharedNoticeShown) {
            Button("OK", role: .cancel) { shared?.notice = nil }
        } message: {
            Text(shared?.notice ?? "")
        }
        .overlay(alignment: .top) {
            if selection.isOn {
                SelectionHeader(selection: selection, visible: visibleIDs)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if selection.isOn {
                SelectionBar(model: model, selection: selection, sheet: $selectionSheet)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if selection.showsTray {
                DragTray(model: model, selection: selection)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(Motion.snappy, value: selection.isOn)
        .motion(Motion.snappy, value: selection.showsTray)
        .onDrop(of: [.plainText, .utf8PlainText], delegate: DragWatcher(selection: selection))
        .sensoryFeedback(.selection, trigger: selection.ticks)
        .environment(\.taskSelection, selection)
        .tint(theme.accent.color)
        .allowsHitTesting(openTask == nil)
        .accessibilityHidden(openTask != nil)
        .overlay {
            if let openTask {
                TaskDetailScreen(model: model, taskID: openTask) {
                    if self.openTask == openTask { self.openTask = nil }
                }
                .id(openTask)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .motion(Motion.smooth, value: openTask)
        .overlay(alignment: .bottom) {
            if let pending = model.pendingDelete {
                UndoBar(pending.title, until: pending.until, onUndo: model.undoDelete)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, openTask == nil && selection.isOn ? Space.s8 + Space.s6 : undoBottom)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if let last = model.lastCompleted {
                UndoBar(last.line ?? "Completed “\(last.title)”", onUndo: { Task { await model.undoCompletion() } }, onDismiss: model.dismissUndo)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, undoBottom)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(Motion.smooth, value: model.lastCompleted)
        .motion(Motion.smooth, value: model.pendingDelete)
        .sheet(item: $making) { kind in
            if kind == .smart {
                SmartListEditor(model: model) { making = nil }
            } else {
                NewListSheet(model: model, kind: kind) { made in
                    making = nil
                    if let made { openList = made }
                }
            }
        }
        .sheet(item: $selectionSheet) { sheet in
            let ids = selection.ids
            let done = {
                selectionSheet = nil
                selection.end()
            }
            switch sheet {
            case .move: MoveSheet(model: model, ids: ids, onDone: done)
            case .tag: TagSheet(model: model, ids: ids, onDone: done)
            case .date:
                if let first = ids.first {
                    ScheduleSheet(model: model, target: ScheduleTarget(id: first, kind: .when, others: Array(ids.subtracting([first]))), onDone: done)
                }
            }
        }
        .sensoryFeedback(.success, trigger: model.completions)
        .sheet(item: $addingTo) { bucket in
            QuickAddView(model: model, bucket: bucket) { addingTo = nil }
        }
        .setAlarmSheet(Binding(get: { model.alarmDraft }, set: { model.alarmDraft = $0 }), maker: model.alarmMaker) { made in
            model.notice = made.line
        }
        .confirmationDialog(
            model.alarmQuestion?.title ?? "", isPresented: alarmAsked, titleVisibility: .visible
        ) {
            Button("Delete, keep the alarm") { Task { await model.answerAlarmQuestion(keepAlarms: true) } }
            Button("Delete both", role: .destructive) { Task { await model.answerAlarmQuestion(keepAlarms: false) } }
            Button("Cancel", role: .cancel) { model.cancelAlarmQuestion() }
        }
        .alert("Tasks", isPresented: noticeShown) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .task {
            await model.load()
            takeRequests()
            if let shared {
                model.refresher.add("shared lists") { await shared.refresh(); return .done }
                await shared.refresh()
            }
        }
        .onChange(of: model.requestedTask) { takeRequests() }
        .onChange(of: model.requestedSharedRoom) { takeRequests() }
        .onChange(of: model.tasks.map(\.id)) { takeRequests() }
        .onChange(of: shared?.requestedLinkedRoom, initial: true) {
            guard let room = shared?.requestedLinkedRoom else { return }
            shared?.requestedLinkedRoom = nil
            openShared = SharedOpen(room: room, task: nil)
        }
        .onChange(of: model.phase) { takeRequests() }
        .onChange(of: model.requestedQuickAdd) { takeRequests() }
        .onChange(of: bucket) { selection.end() }
        .onChange(of: showsLists) { selection.end() }
        .onChange(of: openList) { selection.end() }
        .onDisappear {
            Task { await model.finishPendingDelete() }
        }
    }

    private var sharedNoticeShown: Binding<Bool> {
        Binding(get: { shared?.notice != nil }, set: { if !$0 { shared?.notice = nil } })
    }

    /// Opens the Share sheet for a project, or an area with no projects in it.
    private func startSharing(_ id: UUID) {
        guard let list = model.list(id) else { return }
        if list.kind == .area, !model.projects(in: id, status: nil).isEmpty {
            model.notice = "Move this area's projects out first, or share each project on its own."
            return
        }
        sharing = list
    }

    private func closeList() {
        openList = nil
    }

    /// The tasks on screen now, for Select all.
    private var visibleIDs: [UUID] {
        if let id = openList, let list = model.list(id) {
            switch list.kind {
            case .project: return model.sections(of: list).flatMap(\.tasks).map(\.id)
            case .area: return model.looseTasks(in: list).map(\.id)
            case .smart: return model.tasks(matching: list.rules ?? SmartRules()).map(\.id)
            }
        }
        guard !showsLists else { return [] }
        switch bucket {
        case .upcoming:
            return (model.upcoming.flatMap { $0.tasks + $0.deadlines } + model.later).map(\.id)
        case .logbook:
            return model.logbook().flatMap(\.tasks).map(\.id)
        default:
            return model.tasks(in: bucket).map(\.id)
        }
    }

    private var alarmAsked: Binding<Bool> {
        // A button's own answer is taken first; this only closes the question after a tap outside.
        Binding(get: { model.alarmQuestion != nil }, set: { _ in })
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }

    /// Opens what home search or the tile asked for: a task, in its list and open, or quick add.
    private func takeRequests() {
        guard model.phase == .ready else { return }
        if let task = model.takeRequestedTask() {
            let id = task.id
            bucket = TaskRules.bucket(of: task, today: model.today)
            showsLists = false
            openList = nil
            showsWaiting = false
            openShared = nil
            openTask = id
        }
        if let room = model.requestedSharedRoom {
            model.requestedSharedRoom = nil
            showsLists = false
            openList = nil
            showsWaiting = false
            openShared = SharedOpen(room: room, task: nil)
        }
        if model.requestedQuickAdd {
            model.requestedQuickAdd = false
            addingTo = .inbox
        }
    }

    /// As on the glass canvas: back, "Tasks" in the middle, then More (Ask, Today's options) and New,
    /// with the pills under it saying which list is showing.
    private var header: some View {
        let ready = model.phase == .ready
        return VStack(alignment: .leading, spacing: Space.s4) {
            ModuleHeader("Tasks", onBack: onClose) {
                if ready, !selection.isOn {
                    AskTotalityButton(context: AIAskContext(module: .tasks))
                    if bucket == .today, !showsLists {
                        HeaderMenu("More", systemImage: "ellipsis") {
                            Toggle("Split into morning, afternoon and evening", isOn: $splitToday)
                        }
                    }
                }
            }
            if ready, model.waitingReminders > 0 { WaitingRemindersLine(count: model.waitingReminders) }
            if ready {
                // The canvas's controls (2026-12-02): what's due, then the list showing as one solid
                // button that opens the others, and New beside it.
                VStack(spacing: Space.s3) {
                    if !showsLists, let summary = dueSummary {
                        Text(summary)
                            .font(Typeface.micro)
                            .monospacedDigit()
                            .foregroundStyle(Theme.current.textPrimary.color)
                            .padding(.horizontal, Space.s2 + Space.s1 / 2)
                            .padding(.vertical, Space.s1)
                            .frame(minHeight: Space.s5)
                            .background(Theme.current.textPrimary.color.opacity(Glass.chip), in: Capsule())
                    }
                    HStack(spacing: Space.s2) {
                        listMenu
                        newButton
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, Space.s2)
            }
        }
        .headerPageInsets()
    }

    /// "3 due today · 1 overdue", or nothing when Today is clear.
    private var dueSummary: String? {
        let due = model.count(.today)
        let overdue = model.overdue
        guard due > 0 || overdue > 0 else { return nil }
        return overdue > 0 ? "\(due) due today · \(overdue) overdue" : "\(due) due today"
    }

    /// The list showing, as one solid button; it opens Lists and every built-in list.
    private var listMenu: some View {
        let theme = Theme.current
        return Menu {
            Button { withMotion(Motion.snappy) { showsLists = true } } label: {
                if showsLists { Label("Lists", systemImage: "checkmark") } else { Text("Lists") }
            }
            Divider()
            ForEach(Self.pillOrder) { item in
                Button {
                    withMotion(Motion.snappy) {
                        showsLists = false
                        bucket = item
                    }
                } label: {
                    if !showsLists, bucket == item { Label(pillTitle(item), systemImage: "checkmark") } else { Text(pillTitle(item)) }
                }
                .accessibilityLabel(pillLabel(item))
            }
        } label: {
            HStack(spacing: Space.s2) {
                Text(showsLists ? "Lists" : bucket.name)
                    .font(Typeface.callout.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(Typeface.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(theme.accentOn.color)
            .padding(.horizontal, Space.s5)
            .padding(.vertical, Space.s2)
            .frame(minHeight: Metric.headerButton)
            .background(theme.accent.color, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("List: \(showsLists ? "Lists" : bucket.name)")
    }

    /// New beside the list: a task, or on Lists a choice of task, project, area or smart list.
    @ViewBuilder private var newButton: some View {
        let label = Image(systemName: "plus")
            .font(Typeface.headline)
            .foregroundStyle(Theme.current.textPrimary.color)
            .fixedIcon()
            .frame(width: Metric.headerButton + Space.s5, height: Metric.headerButton)
            .neumorphic(.raised, in: Capsule())
            .contentShape(Capsule())
        if showsLists {
            Menu {
                Button("New task", systemImage: "plus") { addingTo = .inbox }
                Button("New project", systemImage: "circle") { making = .project }
                Button("New area", systemImage: "square.stack") { making = .area }
                Button("New smart list", systemImage: "line.3.horizontal.decrease") { making = .smart }
            } label: { label }
                .accessibilityLabel("New")
        } else {
            Button { addingTo = bucket == .logbook ? .inbox : bucket } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("New task")
                .keyboardShortcut("n", modifiers: .command)
        }
    }

    /// "Today · 4": Inbox and Today show what's in them, as the old list of lists did.
    private func pillTitle(_ item: TaskBucket) -> String {
        let count = item == .inbox || item == .today ? model.count(item) : 0
        return count > 0 ? "\(item.name) · \(count)" : item.name
    }

    private func pillLabel(_ item: TaskBucket) -> String {
        var parts = [item.name]
        if item == .inbox || item == .today, model.count(item) > 0 { parts.append(model.count(item) == 1 ? "1 task" : "\(model.count(item)) tasks") }
        if item == .today, model.overdue > 0 { parts.append("\(model.overdue) overdue") }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var front: some View {
        VStack(spacing: 0) {
            if isOffline && model.phase == .ready {
                OfflineLine()
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
            if model.refreshFailed && model.phase == .ready {
                FailedRefreshCard(hasSaved: !model.tasks.isEmpty) { Task { await model.load() } }
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
            switch model.phase {
            case .loading:
                SkeletonList(rows: 6)
                    .padding(Space.s4)
                    .frame(maxHeight: .infinity, alignment: .top)
            case .failed:
                TasksMessage(
                    systemImage: "exclamationmark.triangle", title: "Your tasks didn't open",
                    detail: "This device's storage couldn't be read. Close Tasks and try again. Nothing has been changed."
                )
                .pullsToRefresh(with: model.refresher)
            case .ready:
                if showsLists {
                    ListsOverview(
                        model: model,
                        onBucket: { item in withMotion(Motion.snappy) { showsLists = false; bucket = item } },
                        onList: { openList = $0 },
                        onNew: { making = $0 },
                        shared: shared,
                        onShared: { openShared = SharedOpen(room: $0, task: nil) },
                        onWaiting: { showsWaiting = true }
                    )
                } else {
                    TaskListView(
                        model: model, bucket: bucket, openTask: $openTask, shared: shared,
                        onOpenShared: { room, task in openShared = SharedOpen(room: room, task: task) },
                        onAddToday: { addingTo = .today },
                        onSeeUpcoming: { withMotion(Motion.snappy) { bucket = .upcoming } }
                    )
                    .id(bucket)
                }
            }
        }
    }
}

struct TasksMessage: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        ScrollView {
            ProblemCard(title, systemImage: systemImage, detail: detail)
                .padding(Space.s4)
        }
    }
}

/// A shared list open over Tasks, maybe at one of its tasks.
struct SharedOpen: Hashable {
    let room: String
    let task: UUID?
}
