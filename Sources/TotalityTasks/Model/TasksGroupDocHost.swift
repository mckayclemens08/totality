import SwiftUI
import TotalityCore
import TotalityUI

/// Group doc host registered by `TotalityTasks` via `ModuleRegistry` so Groups can create,
/// preview, snapshot, view, edit, and comment on shared task lists without importing `TotalityTasks`.
public struct TasksGroupDocHost: GroupDocHosting, Sendable {
    public let docKind: GroupDocKind = .list
    private let loadList: (@Sendable (ContentRef) async throws -> (list: TaskList, tasks: [TaskItem])?)?

    public init(loadList: (@Sendable (ContentRef) async throws -> (list: TaskList, tasks: [TaskItem])?)? = nil) {
        self.loadList = loadList
    }

    public func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        let state = SharedListState.build(room: room, history: replay.sanitizedHistory)
        let total = state.liveTasks.count
        let open = state.openCount
        let excerpt: String? = state.isComplete
            ? (total == 0 ? "No tasks" : "\(open) open · \(total) total")
            : nil
        return GroupDocPreview(
            docID: state.list?.id ?? replay.docID,
            title: state.displayName,
            excerpt: excerpt,
            itemCount: state.isComplete ? total : nil,
            ref: nil,
            isComplete: state.isComplete && !replay.isVoided,
            isClosed: state.isClosed || replay.isClosed,
            hasUnreadable: replay.hasUnreadable || state.unreadable > 0
        )
    }

    public func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        let state = SharedListState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete, !state.isClosed else { return [] }
        return try state.snapshotPosts()
    }

    public func handoverPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        let state = SharedListState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete, !state.isClosed else { return [] }
        return try state.snapshotPosts(withComments: false)
    }

    /// Some may have come to this phone only in a copy of the list.
    public func handoverComments(room: String, replay: GroupDocReplay) -> [GroupDocComment] {
        let known = Set(replay.comments.map(\.id))
        let copied = SharedListState.build(room: room, history: replay.sanitizedHistory).comments.filter { !known.contains($0.id) }
        return (replay.comments + copied.map {
            GroupDocComment(id: $0.id, targetID: $0.taskID, author: $0.author, date: $0.date, text: $0.text)
        }).sorted { $0.date < $1.date }
    }

    public func export(room: String, replay: GroupDocReplay) -> GroupDocExport? {
        guard !replay.isVoided else { return nil }
        let state = SharedListState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete else { return nil }
        let lines = state.liveTasks.map { "- [\($0.task.isCompleted ? "x" : " ")] \($0.task.title)" + ($0.assignee.map { " (@\($0))" } ?? "") }
        let text = "# \(state.displayName)\n\n" + lines.joined(separator: "\n") + "\n"
        return GroupDocExport(title: state.displayName, fileExtension: "md", text: text)
    }

    public func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        var listTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var sourceTasks: [TaskItem] = []
        if let ref, let loadList, let loaded = try await loadList(ref) {
            if listTitle.isEmpty {
                listTitle = loaded.list.displayName
            }
            sourceTasks = loaded.tasks
        }
        let cleanTitle = listTitle.isEmpty ? "Shared list" : listTitle
        let now = Date()
        let list = TaskList(id: UUID(), name: cleanTitle, kind: .project, createdAt: now)
        var payloads = [try SharedPost(kind: .list, list: list).encoded()]
        for (index, item) in sourceTasks.enumerated() {
            var copy = item
            copy.listID = list.id
            copy.headingID = nil
            copy.reminders = []
            copy.nagging = nil
            copy.snoozedUntil = nil
            if copy.order == 0 {
                copy.order = Double(index + 1)
            }
            payloads.append(try SharedPost(kind: .task, task: copy).encoded())
        }
        return (list.id, payloads)
    }

    @MainActor
    public func view(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        AnyView(TasksGroupDocView(
            room: room,
            accessLevel: accessLevel,
            replay: replay,
            postMutation: postMutation,
            postComment: postComment
        ))
    }
}

private struct TasksGroupDocView: View {
    let room: String
    let accessLevel: Int
    let replay: GroupDocReplay
    let postMutation: GroupDocEventPoster
    let postComment: GroupDocCommentPoster

    @State private var state: SharedListState
    @State private var renaming: Renaming?
    @State private var newName = ""
    @State private var removing: SharedTask?
    @State private var dating: SharedTask?
    @State private var date = Date()
    @State private var comments: [GroupDocComment]
    @State private var isClosed: Bool
    @State private var isVoided: Bool
    @State private var accessLost = false

    @State private var addingTask = false
    @State private var newTaskTitle = ""
    @State private var isBusy = false
    @State private var errorMessage: String?

    init(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) {
        self.room = room
        self.accessLevel = accessLevel
        self.replay = replay
        self.postMutation = postMutation
        self.postComment = postComment
        let built = SharedListState.build(room: room, history: replay.sanitizedHistory)
        _state = State(initialValue: built)
        _comments = State(initialValue: replay.comments)
        _isClosed = State(initialValue: built.isClosed || replay.isClosed)
        _isVoided = State(initialValue: replay.isVoided)
    }

    private var list: TaskList? { state.list }
    private var tasks: [SharedTask] { state.liveTasks }
    private var isComplete: Bool { state.isComplete }
    /// What's being renamed: the list, or one of its tasks.
    private enum Renaming: Equatable {
        case list
        case task(UUID)
    }

    private var canEdit: Bool {
        accessLevel >= 50 && !isClosed && !isVoided && !accessLost
    }

    private var canComment: Bool {
        accessLevel >= 25 && !isClosed && !isVoided && !accessLost
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s4) {
                if accessLost {
                    ProblemCard(
                        "No access",
                        systemImage: "lock.slash",
                        detail: "Your access changed, so this list closed on this device."
                    )
                } else if isVoided {
                    ProblemCard(
                        "Couldn’t open list",
                        systemImage: "exclamationmark.triangle",
                        detail: GroupDocReplay.voidMessage
                    )
                } else if !isComplete {
                    EmptyCard(
                        "Waiting for a copy",
                        systemImage: "hourglass",
                        detail: "This device doesn’t have the start of this list yet."
                    )
                } else {
                    HStack(alignment: .center, spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(list?.displayName ?? "Shared list")
                                .font(Typeface.title)
                                .foregroundStyle(theme.textPrimary.color)
                            Label(
                                canEdit ? "Can edit" : (canComment ? "Can comment" : "View only"),
                                systemImage: "lock"
                            )
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                        if canEdit {
                            HeaderButton("Rename", systemImage: "pencil") {
                                newName = list?.displayName ?? ""
                                renaming = .list
                            }
                            HeaderPill("New task", systemImage: "plus", isProminent: true) {
                                newTaskTitle = ""
                                addingTask = true
                            }
                        }
                    }

                    if tasks.isEmpty {
                        EmptyCard("No tasks yet", systemImage: "checklist") {
                            if canEdit {
                                HeaderPill("New task", isProminent: true) {
                                    newTaskTitle = ""
                                    addingTask = true
                                }
                            }
                        }
                    } else {
                        VStack(spacing: Space.s2) {
                            ForEach(tasks) { sharedTask in
                                taskRow(sharedTask)
                                    .reorderable(sharedTask.id, enabled: canEdit && !isBusy) { moved in
                                        Task { await send(state.movePosts(moved, onto: sharedTask.id, at: Date())) }
                                    }
                            }
                        }
                    }

                    if !state.activity.isEmpty {
                        SectionLabel("Activity")
                        ForEach(state.activity.reversed()) { entry in
                            if let item = state.tasks[entry.taskID] {
                                Text(SharedActivityText.describe(entry, title: item.task.displayTitle, who: entry.actor, name: { $0 }))
                                    .font(Typeface.callout)
                            }
                        }
                    }
                    if !comments.isEmpty || canComment {
                        commentsSection
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Backdrop())
        .sheet(isPresented: $addingTask) {
            newTaskSheet
        }
        .clearsBottomBar()
        .confirmationDialog("Remove this task for everyone?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { task in
            Button("Remove", role: .destructive) { Task { await removeTask(task) } }
        }
        .onChange(of: replay) { take(replay) }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { what in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(what) }
        }
        .sheet(item: $dating) { task in
            dateSheet(task)
        }
    }

    /// Someone else changed the list while it's open.
    private func take(_ replay: GroupDocReplay) {
        guard !accessLost else { return }
        let built = SharedListState.build(room: room, history: replay.sanitizedHistory)
        state = built
        comments = replay.comments
        isClosed = built.isClosed || replay.isClosed
        isVoided = replay.isVoided
    }

    private func taskRow(_ sharedTask: SharedTask) -> some View {
        let theme = Theme.current
        let task = sharedTask.task
        return HStack(spacing: Space.s3) {
            if canEdit {
                Button {
                    Task { await toggleTask(sharedTask) }
                } label: {
                    Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(Typeface.title)
                        .foregroundStyle(task.isCompleted ? theme.accent.color : theme.textSecondary.color)
                }
                .buttonStyle(TextPress())
                .disabled(isBusy)
                .accessibilityLabel(task.isCompleted ? "Mark open" : "Mark done")
            } else {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .foregroundStyle(task.isCompleted ? theme.accent.color : theme.textTertiary.color)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: Space.s1) {
                Text(task.displayTitle)
                    .font(Typeface.headline)
                    .strikethrough(task.isCompleted)
                    .foregroundStyle(task.isCompleted ? theme.textSecondary.color : theme.textPrimary.color)
                let words = [assignee(of: sharedTask), task.when.map { TaskText.deadline($0, today: TaskDay(Date(), in: .current), in: .current) }]
                    .compactMap { $0 }.joined(separator: " · ")
                if !words.isEmpty {
                    Text(words)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
            if canEdit {
                HeaderMenu("Edit \(task.displayTitle)", systemImage: "ellipsis") {
                    Button("Rename", systemImage: "pencil") {
                        newName = task.title
                        renaming = .task(sharedTask.id)
                    }
                    Menu("Assign to", systemImage: "person.crop.circle.badge.plus") {
                        ForEach(state.members.filter({ $0.role.canEdit && !$0.isInvited }), id: \.username) { member in
                            Button(member.username) { assign(sharedTask.id, to: member.username) }
                        }
                        Button("Nobody") { assign(sharedTask.id, to: nil) }
                    }
                    Button("Date", systemImage: "calendar") {
                        date = task.when?.start(in: .current) ?? Date()
                        dating = sharedTask
                    }
                }
                .disabled(isBusy)
                Button {
                    removing = sharedTask
                } label: {
                    Image(systemName: "trash")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textTertiary.color)
                        .padding(Space.s2)
                }
                .buttonStyle(TextPress())
                .disabled(isBusy)
                .accessibilityLabel("Remove \(task.displayTitle)")
            }
        }
        .itemCard()
    }

    private var commentsSection: some View {
        GroupDocCommentsSection(comments: comments, canComment: canComment, isBusy: isBusy) { text in
            await sendComment(text)
        }
    }

    private var newTaskSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                TextField("", text: $newTaskTitle, prompt: placeholder("Task"))
                    .font(Typeface.body)
                    .raisedField()
                    .disabled(isBusy)
                Spacer()
            }
            .padding(Space.s4)
            .background(Backdrop())
            .sheetHeader("New task", close: "Cancel", isCloseDisabled: isBusy, onClose: { addingTask = false }) {
                HeaderPill("Add", isProminent: true) {
                    Task { await addTask() }
                }
                .disabled(isBusy || newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .interactiveDismissDisabled(isBusy)
        .presentationDetents([.medium])
    }

    /// The name shown for who has a task; someone who can't edit any more no longer holds it.
    private func assignee(of task: SharedTask) -> String? {
        state.members.isEmpty ? task.assignee : state.assignee(of: task)
    }

    private func dateSheet(_ task: SharedTask) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    DateTimeField("Date", selection: $date, displayedComponents: .date)
                        .look(.month)
                    if task.task.when != nil {
                        HeaderPill("No date") { setDay(nil, on: task.id) }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Date", close: "Cancel", onClose: { dating = nil }) {
                HeaderPill("Set", isProminent: true) { setDay(TaskDay(date, in: .current), on: task.id) }
                    .disabled(isBusy)
            }
        }
        .presentationDetents([.large])
    }

    private func setDay(_ day: TaskDay?, on id: UUID) {
        dating = nil
        let post = state.changePost(id, at: Date()) { $0.when = day }
        Task { await send([post].compactMap { $0 }) }
    }

    private func assign(_ id: UUID, to username: String?) {
        let post = state.assignPost(id, to: username, at: Date())
        Task { await send([post].compactMap { $0 }) }
    }

    private func rename(_ what: Renaming) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let post = switch what {
        case .list: state.renamePost(name, at: Date())
        case .task(let id): state.changePost(id, at: Date()) { $0.title = name }
        }
        Task { await send([post].compactMap { $0 }) }
    }

    /// Posts changes one at a time, showing each as it goes. False when one didn't go.
    @discardableResult
    private func send(_ posts: [SharedPost]) async -> Bool {
        guard canEdit, !isBusy, !posts.isEmpty else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            for post in posts {
                try await postMutation(try post.encoded())
                state.showSent(post)
            }
            return true
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    private func addTask() async {
        guard let post = state.addPost(newTaskTitle, at: Date()) else { return }
        if await send([post]) {
            addingTask = false
            newTaskTitle = ""
        }
    }

    private func toggleTask(_ sharedTask: SharedTask) async {
        let now = Date()
        let post = state.changePost(sharedTask.id, at: now) { $0.completedAt = $0.isCompleted ? nil : now }
        await send([post].compactMap { $0 })
    }

    private func removeTask(_ sharedTask: SharedTask) async {
        await send([SharedPost(kind: .removeTask, taskID: sharedTask.id)])
    }

    private func sendComment(_ text: String) async -> Bool {
        guard canComment, !isBusy else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            let body = try GroupDocCommentPost(targetID: nil, text: trimmed).encoded()
            try await postComment(body)
            comments.append(GroupDocComment(
                id: UUID().uuidString,
                targetID: nil,
                author: "You",
                date: Date(),
                text: String(trimmed.prefix(GroupDocCommentPost.maxLength))
            ))
            return true
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    private func wipeLocalStateForAccessLoss() {
        accessLost = true
        addingTask = false
        state = SharedListState(room: room)
        renaming = nil
        dating = nil
        comments = []
        newTaskTitle = ""
        errorMessage = nil
    }
}
