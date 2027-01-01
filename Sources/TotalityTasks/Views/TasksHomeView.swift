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
    private let reviews: [TaskReview]
    private let cancelReview: (ContentRef) async throws -> Void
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
    @AppStorage("tasks.splitToday") private var savedSplit = true
    @AppStorage("tasks.progress") private var savedProgress = true
    @State private var localSplit = true
    @State private var localProgress = true
    @State private var routed = false
    /// The When, Move to or Remind me page a screenshot asked for.
    @State private var sampleTarget: ScheduleTarget?

    private var split: Binding<Bool> {
        #if DEBUG
        if model.samplePage != nil { return $localSplit }
        #endif
        return $savedSplit
    }

    private var progress: Binding<Bool> {
        #if DEBUG
        if model.samplePage != nil { return $localProgress }
        #endif
        return $savedProgress
    }

    private var upcomingReviews: [TaskReview] {
        #if DEBUG
        if model.samplePage != nil { return model.sampleReviews }
        #endif
        return reviews
    }

    private func cancel(_ ref: ContentRef) async throws {
        #if DEBUG
        if model.samplePage != nil { model.sampleReviews.removeAll { $0.id == ref.id }; return }
        #endif
        try await cancelReview(ref)
    }
    @State private var query = ""
    @State private var overview = TaskOverview.projects
    @State private var parentList: UUID?
    @State private var menuPresented = false

    public init(model: TasksModel, shared: SharedListsModel? = nil,
                reviews: [TaskReview] = [], cancelReview: @escaping (ContentRef) async throws -> Void = { _ in },
                onClose: (() -> Void)? = nil) {
        self.reviews = reviews
        self.cancelReview = cancelReview
        self.model = model
        self.shared = shared
        self.onClose = onClose
    }

    public var body: some View {
        withSheets
        .task {
            await model.load()
            #if DEBUG
            routeSample()
            #endif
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
        .onChange(of: visibleIDs) { selection.retainVisible(visibleIDs) }
        .onChange(of: showsWaiting) { selection.end() }
        .onChange(of: openShared) { selection.end() }
        .onChange(of: bucket) { selection.end() }
        .onChange(of: showsLists) { selection.end() }
        .onChange(of: openList) { selection.end() }
        .onDisappear {
            Task { await model.finishPendingDelete() }
        }
    }

    private var screens: some View {
        VStack(spacing: 0) {
            if selection.isOn, openList == nil {
                SelectionHeader(selection: selection, visible: visibleIDs) { selectionSheet = .tag }
            } else { header }
            front
        }
        .background(Backdrop())
        .edgeSwipeBack(backAction, closesModule: !showsLists && bucket == .today)
        .onHomeShortcut(.upcoming, ready: model.phase == .ready) { bucket = .upcoming }
        .overlay {
            if let id = openList {
                ListScreen(model: model, listID: id, onBack: closeList, onOpen: { parentList = id; openList = $0 }, openTask: $openTask, onShare: shared?.isAvailable == true ? { startSharing($0) } : nil)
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
    }

    private var withSelection: some View {
        let theme = Theme.current
        let undoBottom = openTask == nil ? Space.s5 + Metric.addButton : Space.s2
        return screens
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
            if selection.isOn, openList != nil {
                SelectionHeader(selection: selection, visible: visibleIDs) { selectionSheet = .tag }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if selection.isOn {
                SelectionBar(model: model, selection: selection, sheet: $selectionSheet).clearsBottomBar()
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
        // Picking several: the selection bar takes the app bar's place.
        .hidesModuleBar(selection.isOn)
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
    }

    private var withSheets: some View {
        withSelection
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
        .sheet(item: $selectionSheet) { selectionContent($0) }
        .sensoryFeedback(.success, trigger: model.completions)
        .sheet(item: $sampleTarget) { target in
            ScheduleSheet(model: model, target: target) { sampleTarget = nil }
        }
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
    }

    @ViewBuilder private func selectionContent(_ sheet: SelectionSheet) -> some View {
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

    #if DEBUG
    /// Opens the page a screenshot asked for.
    private func routeSample() {
        guard !routed, let page = model.samplePage else { return }
        routed = true
        switch page {
        case "tlist": bucket = .inbox
        case "upcoming": bucket = .upcoming
        case "logbook": bucket = .logbook
        case "projects": showsLists = true
        case "project", "smart":
            overview = page == "smart" ? .smart : .projects
            showsLists = true
            openList = model.lists.first { $0.kind == (page == "smart" ? .smart : .project) }?.id
        case "shared-list", "m-slist":
            overview = .shared
            showsLists = true
            if let room = shared?.lists.first?.room { openShared = SharedOpen(room: room, task: nil) }
        case "task-select":
            selection.begin()
            selection.selectAll(Array(model.todayRows.prefix(2).map(\.id)))
        case "m-tasks": menuPresented = true
        case "quickadd": addingTo = .today
        case "task", "m-task", "m-repeat2": openTask = model.todayRows.dropFirst().first?.id
        case "when": if let id = model.todayRows.dropFirst().first?.id { sampleTarget = ScheduleTarget(id: id, kind: .when) }
        case "pick-list": if let id = model.todayRows.dropFirst().first?.id { sampleTarget = ScheduleTarget(id: id, kind: .move) }
        case "remind-place": if let id = model.todayRows.dropFirst().first?.id { sampleTarget = ScheduleTarget(id: id, kind: .remind) }
        default: break
        }
    }
    #endif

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
        openList = parentList
        parentList = nil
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
        case .today: return model.todayRows.map(\.id)
        case .upcoming:
            return (model.upcoming.flatMap { $0.tasks + $0.deadlines } + model.later).map(\.id)
        case .logbook:
            return model.logbook(matching: query).flatMap(\.tasks).map(\.id)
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

    private var backAction: (() -> Void)? {
        if showsLists { return { showsLists = false } }
        if bucket != .today { return { bucket = .today } }
        return onClose
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if !showsLists && bucket == .today {
                HStack(spacing: Space.s2) {
                    Text("Today").font(Typeface.hero).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if model.phase == .ready {
                        HeaderButton("New task", systemImage: "plus") { addingTo = .today }
                            .keyboardShortcut("n", modifiers: .command)
                        HeaderMenu("More", systemImage: "ellipsis") { listActions }
                    } else if let onClose {
                        HeaderButton("Home", systemImage: "house", action: onClose)
                    }
                }
            } else {
                ModuleHeader(showsLists ? overview.rawValue : bucket.name, backTitle: "Back", onBack: backAction) {
                    if model.phase == .ready && !selection.isOn {
                        if showsLists {
                            HeaderMenu("New", systemImage: "plus") {
                                Button("New task") { addingTo = .inbox }
                                Button("New project") { making = .project }
                                Button("New area") { making = .area }
                                Button("New smart list") { making = .smart }
                            }
                        } else {
                            HeaderButton("New task", systemImage: "plus") {
                                addingTo = bucket == .logbook ? .inbox : bucket
                            }.keyboardShortcut("n", modifiers: .command)
                        }
                    }
                }
            }
            if model.phase == .ready, !showsLists, bucket == .today {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(Self.pillOrder) { item in
                            FilterPill(pillTitle(item), isSelected: bucket == item) {
                                bucket = item
                            }
                        }
                        ForEach(model.smartLists.filter(\.isPinned)) { list in
                            FilterPill("\(list.displayName) · \(model.tasks(matching: list.rules ?? SmartRules()).count)", isSelected: false) {
                                openList = list.id
                            }
                        }
                    }.padding(.vertical, Space.s1)
                }
                if model.waitingReminders > 0 { WaitingRemindersLine(count: model.waitingReminders) }
            }
        }
        .headerPageInsets()
        .confirmationDialog("Tasks", isPresented: $menuPresented) { listActions }
    }

    private func pillTitle(_ item: TaskBucket) -> String {
        let count = item == .logbook ? 0 : model.count(item)
        return count > 0 ? "\(item.name) · \(count)" : item.name
    }

    @ViewBuilder private var listActions: some View {
        Button("Projects and areas", systemImage: "folder") { overview = .projects; showsLists = true }
        Button("Smart lists", systemImage: "line.3.horizontal.decrease") { overview = .smart; showsLists = true }
        Button("Select", systemImage: "checkmark") { selection.begin() }.disabled(visibleIDs.isEmpty)
        AskTotalityMenuButton(context: AIAskContext(module: .tasks))
        Button("Waiting · \(model.waitingList.open.count)") { showsWaiting = true }
        if let shared {
            Button("Shared lists · \(shared.lists.count + shared.invites.count)") { overview = .shared; showsLists = true }
        }
        Button("New area") { making = .area }
        Button("New smart list") { making = .smart }
        Toggle("Split into morning, afternoon and evening", isOn: split)
        Toggle("Progress and weekly totals", isOn: progress)
        if let onClose { Button("Home", systemImage: "house", action: onClose) }
    }

    @ViewBuilder private var front: some View {
        VStack(spacing: 0) {
            if isOffline && model.phase == .ready {
                OfflineLine()
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
            if model.refreshFailed && model.phase == .ready {
                FailedRefreshCard(hasSaved: !model.tasks.isEmpty || !model.lists.isEmpty) {
                    #if DEBUG
                    if model.samplePage != nil { model.refreshFailed = false; return }
                    #endif
                    Task { await model.load() }
                }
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
                HeaderPill("Try again") { Task { await model.load() } }
            case .ready:
                if showsLists {
                    ListsOverview(
                        model: model,
                        overview: overview,
                        onList: { openList = $0 },
                        onNew: { making = $0 },
                        shared: shared,
                        onShared: { openShared = SharedOpen(room: $0, task: nil) },
                        onWaiting: { showsWaiting = true }
                    )
                } else {
                    TaskListView(
                        model: model, bucket: bucket, openTask: $openTask, query: $query, splitToday: split.wrappedValue, showProgress: progress.wrappedValue, ask: upcomingReviews, cancelReview: cancel, shared: shared,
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
