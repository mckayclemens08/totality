import SwiftUI
import TotalityCore
import TotalityUI

/// A shared list or project: who's in it, its tasks under their headings, and who has each (step 6).
struct SharedListScreen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let shared: SharedListsModel
    let model: TasksModel
    let room: String
    let onBack: () -> Void
    @State var openTask: UUID?
    @State private var sheet: Sheet?
    @State private var adding = false
    @State private var chooseTask = false
    @FocusState private var writing: Bool
    @State private var dictationFailure: String?
    @State private var comment = ""
    @State private var ordering = false
    @State private var showMenu = false
    @State private var leaving = false
    @State private var renaming = false
    @State private var newName = ""
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    enum Sheet: String, Identifiable {
        case people, share
        var id: String { rawValue }
    }

    var body: some View {
        let theme = Theme.current
        Group {
            if let list = shared.list(room) {
                VStack(spacing: 0) {
                    header(list)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Space.s3) {
                            ForEach(Array(list.sections.enumerated()), id: \.offset) { _, section in
                                sectionView(list, heading: section.heading, tasks: section.tasks)
                            }
                            if list.liveTasks.isEmpty {
                                EmptyCard(list.isComplete ? "No tasks yet" : "Waiting for a copy from someone who can edit this list",
                                          systemImage: list.isComplete ? "checklist" : "clock")
                            }
                            activity(list)
                            if list.isEncrypted { EncryptedLabel() }
                            if list.unreadable > 0, !list.isComplete {
                                Label("\(list.unreadable) \(list.unreadable == 1 ? "change" : "changes") from before you joined can't be opened on this device.", systemImage: "lock.trianglebadge.exclamationmark")
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .padding(.horizontal, Space.s4)
                    }
                    .topScrollFade()
                    .refreshable { await shared.refresh() }
                }
                .safeAreaInset(edge: .bottom) { bottomBar(list) }
                .clearsBottomBar()
                // The comment field takes the app bar's place, as in a chat.
                .preference(key: HidesModuleBar.self, value: list.isComplete && !list.isClosed && !list.liveTasks.isEmpty)
                .confirmationDialog("Comment on", isPresented: $chooseTask, titleVisibility: .visible) {
                    ForEach(list.liveTasks) { task in
                        Button(task.task.displayTitle) { post(on: task.id) }
                    }
                } message: {
                    Text("Everyone in the list can read it, viewers too.")
                }
                .confirmationDialog(list.displayName, isPresented: $showMenu) { listMenu(list) }
                .confirmationDialog("Leave this list?", isPresented: $leaving) {
                    Button("Leave list", role: .destructive) {
                        Task { if await shared.leave(room) { onBack() } }
                    }
                }
            } else {
                VStack(spacing: Space.s4) {
                    ModuleHeader("Shared list", backTitle: "Back", onBack: onBack)
                    EmptyCard("This list isn't here any more", systemImage: "list.bullet")
                    Spacer()
                }
                .padding(.horizontal, Space.s4)
                .headerTop()
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .edgeSwipeBack(onBack)
        .overlay {
            if let id = openTask {
                SharedTaskScreen(shared: shared, model: model, room: room, taskID: id) { openTask = nil }
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .motion(Motion.smooth, value: openTask)
        .chatShareSheet(item: $chatShare)
        .onAppear {
            #if DEBUG
            if model.samplePage == "m-slist" { showMenu = true }
            #endif
        }
        .onChange(of: shared.list(room) == nil) {
            if shared.list(room) == nil {
                sheet = nil
                openTask = nil
                adding = false
                renaming = false
                comment = ""
            }
        }
        .alert("Rename list", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await shared.rename(room, to: newName) } }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .people: PeopleSheet(shared: shared, room: room, onShare: { self.sheet = .share }, onLeft: onBack) { self.sheet = nil }
            case .share: ShareSheet(shared: shared, target: .room(room)) { _ in self.sheet = nil }
            }
        }
        .sheet(isPresented: $adding) {
            QuickAddView(model: model, addShared: { title in
                await shared.add(title, to: room)
            }) {
                adding = false
            }
        }
    }

    @ViewBuilder private func bottomBar(_ list: SharedListState) -> some View {
        if list.isComplete, !list.isClosed {
            VStack(alignment: .leading, spacing: Space.s2) {
                if let dictationFailure {
                    Text(dictationFailure).font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
                }
                if !list.liveTasks.isEmpty {
                    CommentBar(
                        text: $comment, writing: $writing,
                        leading: shared.canEdit(room) ? CommentBar.Leading("New task", systemImage: "plus") { adding = true } : nil,
                        failure: $dictationFailure
                    ) {
                        // A comment belongs to a task; with one task there is nothing to ask.
                        if list.liveTasks.count == 1, let only = list.liveTasks.first { post(on: only.id) }
                        else { writing = false; chooseTask = true }
                    }
                } else if shared.canEdit(room) {
                    HeaderButton("New task", systemImage: "plus") { adding = true }
                }
            }
            .padding(Space.s4)
        }
    }

    private func post(on task: UUID) {
        let body = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        Task { if await shared.comment(body, on: task, in: room) { comment = "" } }
    }

    private func header(_ list: SharedListState) -> some View {
        let joined = list.members.filter { !$0.isInvited }
        let others = joined.filter { $0.username != shared.own }.map { shared.shortName(of: $0.username) }
        let who = others.count > 2 ? "\(others.count) others" : FaceStack.names(others)
        let may = joined.allSatisfy { $0.role.canEdit } ? "everyone can edit" : (shared.canEdit(room) ? "you can edit" : "view only")
        let detail = who.isEmpty ? may.prefix(1).uppercased() + may.dropFirst() : "\(who) · \(may)"
        return PageBar(onBack: onBack) {
            PageBarTitle(list.displayName, detail: detail)
        } trailing: {
            HeaderButton("People", systemImage: "person.2") { sheet = .people }
            HeaderMenu("More", systemImage: "ellipsis") { listMenu(list) }
        }.headerPageInsets()
    }

    @ViewBuilder private func listMenu(_ list: SharedListState) -> some View {
        if shared.canEdit(room), list.isComplete {
            Button("Rename", systemImage: "pencil") { newName = list.displayName; renaming = true }
            Button(ordering ? "Done ordering" : "Put in order", systemImage: "arrow.up.arrow.down") { ordering.toggle() }
        }
        Button("View or edit", systemImage: "eye") { sheet = .people }
        if shared.isOwner(room) {
            Button("Share", systemImage: "person.badge.plus") { sheet = .share }
        }
        if chatSharePresenter != nil, list.isEncrypted, !list.isClosed,
           let id = list.list?.id, let own = shared.own, list.member(own)?.isInvited == false,
           let link = SharedRoomLink(kind: .list, room: room, item: id) {
            Button("Send in a chat", systemImage: "bubble.left") {
                chatShare = ShareRequest(roomLink: link, title: list.displayName)
            }
        }
        Button("Leave list", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
            if shared.isOwner(room) { sheet = .people } else { leaving = true }
        }
    }

    @ViewBuilder private func sectionView(_ list: SharedListState, heading: TaskList.Heading?, tasks: [SharedTask]) -> some View {
        let theme = Theme.current
        let done = tasks.filter(\.task.isCompleted).count
        if let heading {
            HStack(spacing: Space.s2) {
                SectionLabel(heading.title)
                Spacer()
                if !tasks.isEmpty {
                    Text("\(done) of \(tasks.count) done").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.top, Space.s3)
        }
        if !tasks.isEmpty {
            GlassGroup {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { Divider() }
                    HStack {
                        SharedTaskRow(shared: shared, list: list, task: task, model: model) { openTask = task.id }
                        if ordering && shared.canEdit(room) {
                            HeaderButton("Move up", systemImage: "arrow.up") {
                                guard index > 0 else { return }
                                Task { await shared.move(task.id, onto: tasks[index - 1].id, in: room) }
                            }.disabled(index == 0)
                        }
                    }
                    .reorderable(task.id, enabled: shared.canEdit(room)) { moved in
                        Task { await shared.move(moved, onto: task.id, in: room) }
                    }
                }
            }
        }
    }

    /// What happened and what was said, newest first, one line each.
    @ViewBuilder private func activity(_ list: SharedListState) -> some View {
        let changes = list.activity.filter { $0.kind != .added }.map { entry in
            ActivityRow(id: "change-\(entry.id)", person: entry.actor, date: entry.date, task: nil,
                        text: SharedActivityText.line(entry, title: list.tasks[entry.taskID]?.task.displayTitle, shared: shared))
        }
        let said = list.comments.filter { list.tasks[$0.taskID]?.removed == false }.map { entry in
            ActivityRow(id: "comment-\(entry.id)", person: entry.author, date: entry.date, task: entry.taskID,
                        text: "\(shared.shortName(of: entry.author)): “\(entry.text)”")
        }
        let rows = (changes + said).sorted { $0.date > $1.date }
        if !rows.isEmpty {
            SectionLabel("Activity")
            GlassGroup {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    if let task = row.task {
                        Button { openTask = task } label: { activityLine(row) }.buttonStyle(SoftPress())
                    } else {
                        activityLine(row)
                    }
                }
            }
        }
    }

    private struct ActivityRow {
        let id: String
        let person: String
        let date: Date
        /// The task a comment is on, which tapping the line opens.
        let task: UUID?
        let text: String
    }

    private func activityLine(_ row: ActivityRow) -> some View {
        HStack(spacing: Space.s3) {
            SharedFace(shared: shared, username: row.person, diameter: Space.s6)
            Text(row.text)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .multilineTextAlignment(.leading)
            Spacer(minLength: Space.s2)
            Text(row.date, style: .time).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }
}

/// Words for what happened.
@MainActor enum SharedActivityText {
    static func line(_ activity: SharedActivity, title: String?, shared: SharedListsModel) -> String {
        describe(activity, title: title, who: shared.shortName(of: activity.actor)) {
            $0 == shared.own ? "you" : shared.shortName(of: $0)
        }
    }

    static func describe(_ activity: SharedActivity, title: String?, who: String, name: (String) -> String) -> String {
        let what = title.map { " “\($0)”" } ?? " this"
        switch activity.kind {
        case .added: return "\(who) added\(what)"
        case .ticked: return "\(who) ticked off\(what)"
        case .unticked: return "\(who) put back\(what)"
        case .dated: return "\(who) changed the date of\(what)"
        case .removed: return "\(who) removed\(what)"
        case .assigned(let to):
            guard let to else { return "\(who) unassigned\(what)" }
            return "\(who) assigned\(what) to \(name(to))"
        }
    }
}

/// One task in a shared list, with its comments and what happened to it.
struct SharedTaskScreen: View {
    let shared: SharedListsModel
    let model: TasksModel
    let room: String
    let taskID: UUID
    let onBack: () -> Void
    @State private var commenting = false
    @State private var draft = ""
    @State private var assigning = false
    @State private var dating = false
    @State private var date = Date()
    @State private var removing = false
    @State private var renaming = false
    @State private var newTitle = ""
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?

    /// Someone removed the task, or this person from the list, while it was open.
    private var isGone: Bool { shared.list(room)?.tasks[taskID]?.removed ?? true }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Task", backTitle: "Back", onBack: onBack) {
                if let list = shared.list(room), !list.isClosed, let task = list.tasks[taskID], !task.removed,
                   shared.canEdit(room) || chatSharePresenter != nil {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        if chatSharePresenter != nil, let own = shared.own, list.member(own)?.isInvited == false {
                            Button("Send in a chat", systemImage: "bubble.left") {
                                chatShare = task.task.messageShare(in: model.calendar)
                            }
                        }
                        if shared.canEdit(room) {
                            Button("Rename", systemImage: "pencil") {
                                newTitle = task.task.title
                                renaming = true
                            }
                            Button("Assign", systemImage: "person.crop.circle.badge.plus") { assigning = true }
                            Button("Date", systemImage: "calendar") {
                                date = task.task.when?.start(in: model.calendar) ?? model.now
                                dating = true
                            }
                            Button("Remove from the list", systemImage: "trash", role: .destructive) { removing = true }
                        }
                    }
                }
            }
            .padding(.horizontal, Space.s4)
            .headerTop()
            if let list = shared.list(room), let task = list.tasks[taskID] {
                ScrollView {
                    content(list, task)
                        .padding(Space.s4)
                    Color.clear.frame(height: Metric.addButton + Space.s5)
                }
            } else {
                Spacer()
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .edgeSwipeBack(onBack)
        .onChange(of: isGone) { _, gone in
            guard gone else { return }
            commenting = false
            assigning = false
            dating = false
            renaming = false
            removing = false
            onBack()
        }
        .overlay(alignment: .bottom) {
            Button { commenting = true } label: {
                Label("Add a comment", systemImage: "bubble.left")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.accent.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .raisedField()
            }
            .buttonStyle(SoftPress())
            .padding(Space.s4)
        }
        .sheet(isPresented: $commenting) {
            CommentSheet(text: $draft) { send in
                commenting = false
                guard send else { return }
                let text = draft
                Task { if await shared.comment(text, on: taskID, in: room) { draft = "" } }
            }
        }
        .sheet(isPresented: $assigning) {
            AssignSheet(shared: shared, room: room, taskID: taskID) { assigning = false }
        }
        .confirmationDialog("Remove this task for everyone?", isPresented: $removing) {
            Button("Remove", role: .destructive) { Task { await shared.remove(task: taskID, from: room) } }
        }
        .sheet(isPresented: $dating) {
            NavigationStack {
                ScrollView {
                    DateTimeField("Date", selection: $date, displayedComponents: .date).look(.month)
                    HeaderPill("No date") { setDate(nil) }
                }.padding(Space.s4).background(Backdrop())
                    .sheetHeader("Date", close: "Cancel", onClose: { dating = false }) {
                        HeaderPill("Set", isProminent: true) { setDate(TaskDay(date, in: model.calendar)) }
                    }
            }
        }
        .alert("Rename task", isPresented: $renaming) {
            TextField("Task", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                Task { await shared.change(taskID, in: room) { $0.title = title } }
            }
        }
        .chatShareSheet(item: $chatShare)
    }

    private func setDate(_ day: TaskDay?) {
        dating = false
        Task {
            await shared.change(taskID, in: room) {
                $0.when = day
                if day == nil { $0.time = nil; $0.isEvening = false }
            }
        }
    }

    private func content(_ list: SharedListState, _ task: SharedTask) -> some View {
        let theme = Theme.current
        let item = task.task
        let assignee = list.assignee(of: task)
        let comments = list.comments(on: taskID)
        let activity = list.activity(on: taskID)
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .top, spacing: Space.s3) {
                if shared.canEdit(room) {
                    TickBox(isDone: item.isCompleted, title: item.displayTitle, tint: TaskTint.of(item)) { Task { await shared.toggle(taskID, in: room) } }
                } else {
                    TickMark(isDone: item.isCompleted).frame(width: Space.s6, height: Space.s6)
                }
                Text(item.displayTitle)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
            }
            HStack(spacing: Space.s1) {
                GlassChip(list.displayName)
                if let when = item.when { GlassChip(TaskText.day(when, today: model.today, in: model.calendar), isSelected: true) }
                if let assignee { GlassChip(shared.shortName(of: assignee), systemImage: "person") }
                else { GlassChip("Unassigned") }
            }
            if list.isEncrypted { EncryptedLabel() }
            if item.hasNotes {
                Text(MentionText.attributed(item.notes).linkingAddresses(webOnly: true)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
            }
            SectionLabel(comments.isEmpty ? "Comments" : "Comments · \(comments.count)")
                .padding(.top, Space.s3)
            VStack(alignment: .leading, spacing: Space.s4) {
                if comments.isEmpty {
                    Text("No comments yet")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
                ForEach(comments) { comment in
                    HStack(alignment: .top, spacing: Space.s3) {
                        SharedFace(shared: shared, username: comment.author, diameter: Space.s6)
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("**\(shared.name(of: comment.author))** · \(comment.date.ago())")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                            Text(MentionText.attributed(comment.text).linkingAddresses(webOnly: true))
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .textSelection(.enabled)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .itemCard()
            if !activity.isEmpty {
                SectionLabel("Activity")
                    .padding(.top, Space.s3)
                ForEach(activity) { line in
                    Text(SharedActivityText.line(line, title: nil, shared: shared) + " · " + line.date.ago())
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
    }
}

/// Writing a comment. A sheet, so the task's screen holds no text field of its own.
struct CommentSheet: View {
    @Binding var text: String
    let onDone: (Bool) -> Void
    @FocusState private var typing: Bool

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.s3) {
                MentionEditor(text: $text, active: typing) { words in
                    TextField("Comment", text: words, prompt: .prompt("Comment"), axis: .vertical)
                        .focused($typing)
                        .lineLimit(3...8)
                        .raisedField(.block)
                }
                EncryptedLabel(detail: "End-to-end encrypted. Everyone in the list can read it, viewers too.")
                Spacer()
            }
            .padding(Space.s4)
            .background(Backdrop())
            .onAppear { typing = true }
            .sheetHeader("Comment", close: "Cancel", onClose: { onDone(false) }) {
                HeaderPill("Send", isProminent: true) { onDone(true) }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .tint(theme.accent.color)
        .halfSheet()
    }
}

extension View {
    /// Drag a task onto another to reorder a shared list.
    @ViewBuilder func reorderable(_ id: UUID, enabled: Bool, onDrop move: @escaping (UUID) -> Void) -> some View {
        if enabled {
            draggable(id.uuidString).dropDestination(for: String.self) { items, _ in
                guard let moved = items.first.flatMap(UUID.init(uuidString:)), moved != id else { return false }
                move(moved)
                return true
            }
        } else {
            self
        }
    }
}
