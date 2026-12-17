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
        guard state.isComplete, !state.isClosed, let post = state.snapshotPost() else {
            return []
        }
        return [try post.encoded()]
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
    let postMutation: GroupDocEventPoster
    let postComment: GroupDocCommentPoster

    @State private var list: TaskList?
    @State private var tasks: [SharedTask]
    @State private var comments: [GroupDocComment]
    @State private var isComplete: Bool
    @State private var isClosed: Bool
    @State private var isVoided: Bool
    @State private var accessLost = false

    @State private var addingTask = false
    @State private var newTaskTitle = ""
    @State private var commentDraft = ""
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
        self.postMutation = postMutation
        self.postComment = postComment
        let built = SharedListState.build(room: room, history: replay.sanitizedHistory)
        _list = State(initialValue: built.list)
        _tasks = State(initialValue: built.liveTasks)
        _comments = State(initialValue: replay.comments)
        _isComplete = State(initialValue: built.isComplete)
        _isClosed = State(initialValue: built.isClosed || replay.isClosed)
        _isVoided = State(initialValue: replay.isVoided)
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
            VStack(alignment: .leading, spacing: Space.s4) {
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
                .buttonStyle(SoftPress())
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
                if let assignee = sharedTask.assignee, !assignee.isEmpty {
                    Text(assignee)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
            if canEdit {
                Button {
                    Task { await removeTask(sharedTask) }
                } label: {
                    Image(systemName: "trash")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textTertiary.color)
                        .padding(Space.s2)
                }
                .buttonStyle(SoftPress())
                .disabled(isBusy)
                .accessibilityLabel("Remove \(task.displayTitle)")
            }
        }
        .itemCard()
    }

    private var commentsSection: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Comments")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            ForEach(comments) { comment in
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(spacing: Space.s2) {
                        Text(comment.author)
                            .font(Typeface.caption.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Text(comment.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text(comment.text)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .itemCard()
            }
            if canComment {
                HStack(alignment: .bottom, spacing: Space.s2) {
                    TextField("", text: $commentDraft, prompt: placeholder("Write a comment…"), axis: .vertical)
                        .font(Typeface.callout)
                        .lineLimit(1...4)
                        .raisedField()
                    HeaderPill("Post", isProminent: true) {
                        Task { await sendComment() }
                    }
                    .disabled(isBusy || commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.top, Space.s2)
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
            .navigationTitle("New task")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { addingTask = false }
                        .disabled(isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task { await addTask() }
                    }
                    .disabled(isBusy || newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        .presentationDetents([.medium])
    }

    private func addTask() async {
        guard canEdit, !isBusy, let list else { return }
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        let now = Date()
        let nextOrder = (tasks.map(\.task.order).max() ?? 0) + 1
        let item = TaskItem(title: trimmed, place: .anytime, listID: list.id, order: nextOrder, createdAt: now)
        do {
            errorMessage = nil
            let payload = try SharedPost(kind: .task, task: item).encoded()
            try await postMutation(payload)
            tasks.append(SharedTask(task: item, assignee: nil, assignedAt: .distantPast, assignedBy: nil, addedBy: "You"))
            addingTask = false
            newTaskTitle = ""
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func toggleTask(_ sharedTask: SharedTask) async {
        guard canEdit, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let now = Date()
        var updated = sharedTask.task
        updated.completedAt = updated.isCompleted ? nil : now
        updated.noteChanges(from: sharedTask.task, at: now)
        do {
            errorMessage = nil
            let payload = try SharedPost(kind: .task, task: updated).encoded()
            try await postMutation(payload)
            if let index = tasks.firstIndex(where: { $0.id == updated.id }) {
                tasks[index].task = updated
            }
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeTask(_ sharedTask: SharedTask) async {
        guard canEdit, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            let payload = try SharedPost(kind: .removeTask, taskID: sharedTask.id).encoded()
            try await postMutation(payload)
            tasks.removeAll { $0.id == sharedTask.id }
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func sendComment() async {
        guard canComment, !isBusy else { return }
        let trimmed = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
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
            commentDraft = ""
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func wipeLocalStateForAccessLoss() {
        accessLost = true
        addingTask = false
        list = nil
        tasks = []
        comments = []
        newTaskTitle = ""
        commentDraft = ""
        errorMessage = nil
    }
}
