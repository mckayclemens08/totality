import SwiftUI
import TotalityCore
import TotalityUI

/// A group database (step 6 mockup, Databases screens 1–8): Table, Board, Gallery, Calendar and Timeline, rows, properties,
/// filters, sorting, grouping and saved views. Editors' views live in a room only the editors are in; a view
/// kept only for yourself stays on this iPhone.
enum PublicImport: Equatable { case added, unfit, failed }

struct DatabaseDocView: View {
    let room: String
    let accessLevel: Int
    let post: GroupDocEventPoster
    let postComment: GroupDocCommentPoster
    let isVoided: Bool
    let isClosed: Bool
    let publishing: PublishingContext?
    let personalAccount: String?

    let replay: GroupDocReplay
    @State var state: DatabaseState
    @State var comments: [GroupDocComment]
    /// What's on screen now: a saved view, or one being changed.
    @State var current: DBView
    @State var savedID: UUID?
    @State var personal: [DBView]
    @State var mine: DatabasePersonal
    @Environment(\.groupDocMenu) var groupMenu
    @Environment(\.docSamplePage) var samplePage
    /// The views only editors get, once their own room has been read.
    @State var editorViews = EditorViews.waiting
    /// Why they didn't load, when there's more to say than that.
    @State var editorProblem: String?
    /// What the editors' room held when it was last read.
    @State var editorList: [DBView] = []
    @Environment(\.editorViews) var editorStore
    @State var accessLost = false
    @State var isBusy = false
    @State var errorMessage: String?
    @State var editing: DBRow?
    @State var showingProperties = false
    @State var showingSettings = false
    @State var showingFilter = false
    @State var showingSave = false
    @State var month: Date = Date()
    @State var showingForms = false
    @State var showingAutomations = false
    /// Made-up rules for a picture; nothing is kept or run.
    @State var sampleRules: (rules: [DBAutomation], runs: [DBAutomationRun])?
    @State var showingExport = false
    /// A timeline row's height, so names and bars line up at any text size.
    @ScaledMetric(relativeTo: .body) var timelineRow = Space.s7
    /// The narrowest a timeline's day gets, and how wide the days have to fill.
    @ScaledMetric(relativeTo: .caption2) var timelineDay = Space.s5
    @State var timelineWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) var typeSize
    @State var showingPublish = false
    @State var openingForm: UUID?
    @State var responding: DBForm?
    /// The row the last response made, so "View row" can open it.
    @State var lastResponse: DBRow?
    @State var publicForm: DBForm?
    @State var importingPublic = false
    @State var scheduledRun: DBAutomationRun?
    /// Scheduled runs already offered since this database was opened, so closing the sheet isn't asked again.
    @State var offeredRuns = Set<UUID>()

    enum EditorViews: Equatable {
        case waiting
        case ready
        /// No room for them yet, and this account can't make one, or couldn't just now.
        case missing(String)
        case failed
    }

    struct EditorViewsKey: Equatable {
        let isEditor: Bool
        let changes: Int?
        let isComplete: Bool
    }

    struct PublicSyncKey: Equatable {
        let forms: [DBForm]
        let schema: DBSchema?
    }

    @State var selectedDay: String?
    @State var tableRows = tablePage
    /// Words being looked for in the rows the view shows. Nil while the search box is away.
    @State var search: String?
    @FocusState var searchFocused: Bool
    @State var renaming: DBProperty?
    @State var newColumnName = ""
    @State var retyping: DBProperty?
    /// The last change of type, while it can be undone.
    @State var converted: DBConversion?
    @State var convertedUntil = Date()
    @Environment(\.docGroupName) var groupName
    @Environment(\.freshDocLevel) private var freshLevel
    @Environment(\.dismiss) private var dismiss

    init(room: String, accessLevel: Int, replay: GroupDocReplay, post: @escaping GroupDocEventPoster,
         postComment: @escaping GroupDocCommentPoster, publishing: PublishingContext? = nil) {
        self.publishing = publishing
        self.room = room
        self.accessLevel = accessLevel
        self.replay = replay
        self.post = post
        self.postComment = postComment
        _comments = State(initialValue: replay.comments)
        isVoided = replay.isVoided
        isClosed = replay.isClosed
        let built = DatabaseState.build(history: replay.sanitizedHistory)
        _state = State(initialValue: built)
        let account = SharedContainer.signedInAccount
        personalAccount = account
        let mine = built.docID.map {
            DatabasePersonal.load($0, account: account, book: DatabaseAutomations.shared.rulesBook)
        } ?? DatabasePersonal()
        _mine = State(initialValue: mine)
        _personal = State(initialValue: mine.views)
        let isEditor = accessLevel >= 50 && !replay.isClosed && !replay.isVoided
        let (first, id) = Self.openingView(canEdit: isEditor, shared: built.schema?.views ?? [], mine: mine,
                                           properties: built.schema?.properties ?? [])
        _current = State(initialValue: first)
        _savedID = State(initialValue: id)
    }

    static func firstView(canEdit: Bool, shared: [DBView], personal: [DBView]) -> DBView? {
        (canEdit ? shared.first : nil) ?? personal.first
    }

    var canEdit: Bool { accessLevel >= 50 && !isClosed && !isVoided && !accessLost }
    var canComment: Bool { accessLevel >= 25 && !isClosed && !isVoided && !accessLost }
    var properties: [DBProperty] { state.schema?.properties ?? [] }
    var shown: [DBRow] {
        DatabaseQuery.search(DatabaseQuery.rows(state.rows, view: current, properties: properties), search ?? "",
                             properties: properties)
    }
    /// Every view the editors share: what their room holds, and any still in the database's own room from
    /// before they had one.
    var sharedViews: [DBView] {
        guard canEdit else { return [] }
        return editorList + (state.schema?.views ?? []).filter { old in !editorList.contains { $0.id == old.id } }
    }
    var saved: DBView? {
        sharedViews.first { $0.id == savedID } ?? personal.first { $0.id == savedID }
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
        header
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if accessLost {
                    ProblemCard("No access", systemImage: "lock.slash",
                                detail: "Your access changed, so this database closed on this device.")
                } else if isVoided {
                    ProblemCard("Couldn’t open database", systemImage: "exclamationmark.triangle", detail: GroupDocReplay.voidMessage)
                } else if !state.isComplete {
                    EmptyCard("Waiting for a copy", systemImage: "hourglass",
                              detail: "This device doesn’t have the start of this database yet.")
                } else {
                    controls
                    if search != nil {
                        HStack(spacing: Space.s2) {
                            SearchBox("Search rows", text: Binding { search ?? "" } set: { search = $0 })
                                .focused($searchFocused)
                            HeaderButton("Close search", systemImage: "xmark") { search = nil }
                        }
                    }
                    content
                    if let saved, current == saved, isEditorsOnly(saved), !state.rows.isEmpty {
                        Label("“\(saved.name)” is encrypted for this database’s editors", systemImage: "lock")
                            .labelStyle(.snug)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    if !comments.isEmpty || canComment {
                        GroupDocCommentsSection(comments: comments, canComment: canComment, isBusy: isBusy) { text in
                            await comment(text)
                        }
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
        .topScrollFade()
        }
        .background(Backdrop().ignoresSafeArea())
        .edgeSwipeBack { dismiss() }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let change = converted, canEdit {
                UndoBar("Changed \(change.after.name) to \(change.after.kind.name)", until: convertedUntil,
                        onUndo: { Task { await undoConversion() } }, onDismiss: { converted = nil })
                    .padding(Space.s4)
            }
        }
        .task(id: convertedUntil) {
            guard converted != nil else { return }
            try? await Task.sleep(for: .seconds(max(0, convertedUntil.timeIntervalSinceNow)))
            if !Task.isCancelled { converted = nil }
        }
        .alert("Rename column", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $newColumnName)
            Button("Save") { if let renaming { rename(column: renaming, to: newColumnName) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $retyping) { property in
            DatabaseTypeSheet(property: property, rows: state.rows, members: state.members,
                              startsAt: samplePage == "db-type" ? .number : nil) { kind in
                await convert(property, to: kind)
            }
        }
        #if DEBUG
        .task { showSample() }
        #endif
        .onChange(of: current) { keepPlace() }
        .onChange(of: savedID) { keepPlace() }
        .onChange(of: canEdit) { _, allowed in
            if !allowed, !personal.contains(where: { $0.id == current.id }) { resetView() }
        }
        .sheet(item: $editing) { row in
            DatabaseRowEditor(row: row, databaseTitle: state.title, properties: properties, members: state.members, canEdit: canEdit,
                              isNew: !state.rows.contains { $0.id == row.id },
                              buttons: buttons, onButton: { await run($0, on: $1) }) { action in
                await save(row: action)
            }
        }
        .sheet(isPresented: $showingProperties) {
            DatabasePropertiesSheet(properties: properties, canEdit: canEdit) { next in
                await saveProperties(next)
            }
        }
        .pageCover(isPresented: $showingAutomations) {
            if let docID = state.docID, let schema = state.schema {
                DatabaseAutomationsSheet(docID: docID, room: room, schema: schema, rows: state.rows, run: run, sample: sampleRules)
            }
        }
        // Rules on this iPhone look at each change it sees, and draft posts for approval.
        .onChange(of: state.rows, initial: true) { observeRules() }
        // Scheduled rules draft their post when their time comes, or here if it already passed.
        .task(id: canEdit ? DatabaseAutomations.shared.rules : []) {
            while !Task.isCancelled, canEdit, let docID = state.docID, let next = DatabaseAutomations.shared.nextRun(for: docID) {
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
                if !Task.isCancelled { observeRules() }
            }
        }
        .sheet(item: $scheduledRun, onDismiss: { observeRules() }) { run in
            if let rule = DatabaseAutomations.shared.rules.first(where: { $0.id == run.rule }) {
                DatabaseScheduledRunSheet(run: run, rule: rule)
            }
        }
        .pageCover(isPresented: $showingForms) {
            DatabaseFormsSheet(state: state, canEdit: canEdit, canRespond: canComment, service: publishing?.service,
                               onSave: { await save(form: $0) },
                               onRespond: { form in later { responding = form } },
                               onPublic: { form in later { publicForm = form } },
                               onOpenRow: { row in later { editing = row } },
                               opening: openingForm)
        }
        .sheet(isPresented: $showingExport) {
            DatabaseExportSheet(title: state.title, text: state.csv())
        }
        .sheet(isPresented: $showingPublish) {
            if let publishing, let docID = state.docID {
                PublishPageSheet(docID: docID, title: Publishing.cleanTitle(state.title),
                                 groupName: Publishing.cleanGroup(publishing.groupName(room)),
                                 canPublish: canEdit && accessLevel >= 75, service: publishing.service,
                                 warning: DatabaseState.publishWarning,
                                 refusal: { await DatabaseRights.publishPage(freshLevel) },
                                 preview: { Text($0).font(Typeface.callout).fixedSize(horizontal: false, vertical: true) }) {
                    state.isComplete ? state.publicText() : nil
                }
            }
        }
        .sheet(item: $publicForm) { form in
            if let publishing, let schema = state.schema {
                PublicFormSheet(form: form, schema: schema, groupName: publishing.groupName(room) ?? "Group",
                                service: publishing.service) { answer in await importPublic(answer, into: form) }
            }
        }
        .onChange(of: replay) { take(replay) }
        .task(id: EditorViewsKey(isEditor: canEdit, changes: editorStore?.changes, isComplete: state.isComplete)) { await loadEditorViews() }
        .task(id: PublicSyncKey(forms: state.forms, schema: state.schema)) { await importAllPublic() }
        .sheet(item: $responding) { form in
            if let schema = state.schema {
                DatabaseFormResponder(form: form, schema: schema, groupName: state.title, members: state.members,
                                      onSubmit: { form, values in await respond(to: form, with: values) },
                                      onViewRow: {
                                          guard let made = lastResponse else { return }
                                          later { editing = state.rows.first { $0.id == made.id } ?? made }
                                      })
            }
        }
        .sheet(isPresented: $showingFilter) {
            DatabaseFilterSheet(view: $current, properties: properties)
        }
        .sheet(isPresented: $showingSettings) {
            DatabaseViewSettings(view: $current, properties: properties)
        }
        .sheet(isPresented: $showingSave) {
            DatabaseSaveView(view: current, properties: properties, canShare: canEdit, updating: saved,
                             updatingShared: saved.map { view in sharedViews.contains { $0.id == view.id } } ?? false,
                             wasForEveryone: saved.map(wasForEveryone) ?? false,
                             editors: state.members.filter { $0.level >= 50 }.count, problem: errorMessage) { view, shared in
                await save(view: view, shared: shared)
            }
        }
    }

    /// The page's one header: back, the database's name over the group and what may be done, a new row and More.
    private var header: some View {
        let open = !accessLost && !isVoided && state.isComplete
        let may = canEdit ? "Can edit" : canComment ? "Can comment" : "View only"
        let title = state.title.isEmpty ? "Database" : state.title
        return PageBar(onBack: { dismiss() }) {
            PageBarTitle(title, detail: !open ? nil : groupName.isEmpty ? may : "\(groupName) · \(may.lowercased())")
        } trailing: {
            if canEdit, open, state.rows.count < DBLimits.rows {
                HeaderButton("New row", systemImage: "plus") {
                    editing = DBRow(order: state.nextOrder, values: newRowValues())
                }
            }
            // More stays when the database can't be shown: leaving or removing it is in there.
            HeaderMenu("More", systemImage: "ellipsis") {
                if open { moreMenu } else { groupMenu }
            }
        }.headerPageInsets()
    }

    @ViewBuilder
    private var moreMenu: some View {
        if canEdit || (canComment && !state.forms.isEmpty) {
            Button("Forms", systemImage: "list.bullet") { showingForms = true }
        }
        if canEdit {
            Button("Rules and buttons", systemImage: "bolt") { showingAutomations = true }
            Button("Properties", systemImage: "line.3.horizontal.decrease") { showingProperties = true }
        }
        Button("Export a spreadsheet", systemImage: "square.and.arrow.down") { showingExport = true }
        groupMenu
        if canEdit, publishing != nil {
            // The whole database as a public page. A form's own link is on the form.
            Button("Publish", systemImage: "globe") { showingPublish = true }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s2) {
                    Menu {
                        Button("Search rows", systemImage: "magnifyingglass") {
                            search = search ?? ""
                            later { searchFocused = true }
                        }
                        // Decision A16 (X78): only editors get theirs; nobody else's phone receives them.
                        viewsMenu
                        Button("Save this view", systemImage: "plus") { showingSave = true }
                        if let saved, isRemovable(saved) {
                            Button("Delete “\(saved.name)”", systemImage: "trash", role: .destructive) {
                                Task { await remove(view: saved) }
                            }
                        }
                    } label: {
                        Label(current.name + (current != saved ? " · Edited" : ""), systemImage: "rectangle.stack")
                            .font(Typeface.callout)
                            .padding(.horizontal, Space.s3)
                            .padding(.vertical, Space.s2)
                            .neumorphic(.raised, in: Capsule())
                    }
                    .accessibilityLabel("Views")
                    HeaderPill(current.filterTitle(properties), systemImage: "line.3.horizontal.decrease", isProminent: !current.filters.isEmpty) { showingFilter = true }
                    HeaderPill(current.sortTitle(properties), systemImage: "arrow.up.arrow.down", isProminent: current.sort != nil) { showingSettings = true }
                    HeaderPill("Group", systemImage: "square.grid.3x1.below.line.grid.1x2", isProminent: current.groupBy != nil) { showingSettings = true }
                }
            }
            // The row runs on to the screen's edge, shadows and all.
            .scrollClipDisabled()
            FilterPills(DBView.Layout.allCases, selection: $current.layout, title: \.name)
        }
    }

    @ViewBuilder
    private var viewsMenu: some View {
        let shared = canEdit ? sharedViews : []
        let loading = canEdit && editorViews == .waiting && editorStore != nil
        if canEdit, editorViews == .failed {
            Section("Editors’ views didn’t load") {
                Button("Try again", systemImage: "exclamationmark.triangle") { Task { await loadEditorViews() } }
            }
        }
        if !shared.isEmpty || !personal.isEmpty || loading {
            Section("Views") {
                ForEach(shared) { view in pick(view, icon: isEditorsOnly(view) ? "lock" : nil) }
                ForEach(personal) { view in pick(view, icon: "person") }
                if loading { Button("Loading…") {}.disabled(true) }
            }
        }
    }

    /// Whether everyone in the database once received this view.
    func wasForEveryone(_ view: DBView) -> Bool {
        view.wasForEveryone == true || state.schema?.views.contains { $0.id == view.id } == true
    }

    /// Whether only editors ever received this view: it's in their own room and was never in the database's.
    func isEditorsOnly(_ view: DBView) -> Bool {
        editorList.contains { $0.id == view.id && $0.wasForEveryone != true }
    }

    @ViewBuilder
    private func pick(_ view: DBView, icon: String?) -> some View {
        let show = {
            current = view
            savedID = view.id
        }
        if let image = view.id == savedID ? "checkmark" : icon {
            Button(view.name, systemImage: image, action: show)
        } else {
            Button(view.name, action: show)
        }
    }

    private func isRemovable(_ view: DBView) -> Bool {
        personal.contains { $0.id == view.id } || sharedViews.contains { $0.id == view.id }
    }

    @ViewBuilder
    private var content: some View {
        let rows = shown
        if state.rows.isEmpty {
            EmptyCard("No rows yet", systemImage: "tablecells")
        } else if rows.isEmpty {
            EmptyCard("No matching rows", systemImage: "line.3.horizontal.decrease.circle") {
                if search?.isEmpty == false {
                    HeaderPill("Clear search") { search = "" }
                } else {
                    HeaderPill("Clear filters") { current.filters = [] }
                }
            }
        } else {
            switch current.layout {
            case .table: table(rows)
            case .board: board(rows)
            case .gallery: gallery(rows)
            case .calendar: calendar(rows)
            case .timeline: timeline(rows)
            }
        }
    }

    // MARK: - Saving

    /// Someone else changed the database while it's open. A saved view being looked at follows its new version
    /// unless it was changed here.
    func take(_ replay: GroupDocReplay) {
        guard !accessLost else { return }
        let before = saved
        let hadSchema = state.schema != nil
        state = DatabaseState.build(history: replay.sanitizedHistory)
        comments = replay.comments
        if !hadSchema || (before != nil && saved == nil) {
            if let docID = state.docID {
                mine = DatabasePersonal.load(docID, account: personalAccount, book: DatabaseAutomations.shared.rulesBook)
                personal = mine.views
            }
            // The first copy to arrive opens where the person was; a view that was deleted gives way.
            if hadSchema {
                resetView()
            } else {
                (current, savedID) = Self.openingView(canEdit: canEdit, shared: sharedViews, mine: mine, properties: properties)
            }
        } else if let before, current == before, let after = saved {
            current = after
        }
    }

    func newRowValues() -> [String: String] {
        // A row added from a calendar day starts on that day.
        guard current.layout == .calendar, let day = selectedDay, let date = dateProperty else { return [:] }
        return [date.id.uuidString: day]
    }

    func send(_ change: DatabasePost) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            try await post(try change.encoded())
            state.apply(change)
            return true
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                accessLost = true
                state = DatabaseState()
                personal = []
                comments = []
                forgetEditorViews()
            } else {
                errorMessage = "Couldn’t save. Your change is still here; try again."
            }
            return false
        }
    }

    func comment(_ text: String) async -> Bool {
        guard canComment, !isBusy, !text.isEmpty else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            try await postComment(try GroupDocCommentPost(text: text).encoded())
            comments.append(GroupDocComment(id: UUID().uuidString, author: "You", date: Date(),
                                            text: String(text.prefix(GroupDocCommentPost.maxLength))))
            return true
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                accessLost = true
                state = DatabaseState()
                comments = []
                forgetEditorViews()
            } else {
                errorMessage = "Couldn’t post your comment. It’s still here; try again."
            }
            return false
        }
    }

    /// Looks at the rows for rules, then offers a scheduled run that is waiting. Someone who can no longer
    /// edit keeps their rules but they draft nothing.
    func observeRules() {
        guard canEdit, let docID = state.docID else { return }
        let rules = DatabaseAutomations.shared
        rules.observe(docID: docID, rows: state.rows, properties: properties)
        guard scheduledRun == nil, let run = rules.scheduledRuns(for: docID).first(where: { !offeredRuns.contains($0.id) }) else { return }
        offeredRuns.insert(run.id)
        later { scheduledRun = run }
    }

    /// A button rule: changes its rows for everyone, in as few posts as fit.
    func run(_ button: DBAutomation) async -> Bool {
        guard canEdit, let docID = state.docID else { return false }
        // Each batch is made from the rows as they are then. One changed or removed meanwhile by someone else
        // keeps their change.
        var left = Set(button.buttonChanges(state.rows).map(\.id))
        while true {
            let waiting = button.buttonChanges(state.rows).filter { left.contains($0.id) }
            guard !waiting.isEmpty else { return true }
            func post(_ count: Int) -> DatabasePost {
                var post = DatabasePost(kind: .dbRows, docID: docID, rows: Array(waiting.prefix(count)))
                post.editsOnly = true
                post.changed = Dictionary((post.rows ?? []).compactMap { next in
                    state.rows.first { $0.id == next.id }.map { (next.id.uuidString, next.cells(changedFrom: $0)) }
                }, uniquingKeysWith: { first, _ in first })
                return post
            }
            var size = min(waiting.count, 100)
            while size > 1, (try? post(size).encoded()) == nil { size /= 2 }
            guard await send(post(size)) else { return false }
            left.subtract(waiting.prefix(size).map(\.id))
        }
    }

    /// This database's button rules, for a row's page.
    var buttons: [DBAutomation] {
        guard canEdit, let docID = state.docID else { return [] }
        return DatabaseAutomations.shared.rules(for: docID).filter { $0.trigger == .button }
    }

    /// A button rule on one row. Gives the row as it is now, or nil if it couldn't be saved.
    func run(_ button: DBAutomation, on id: UUID) async -> DBRow? {
        guard canEdit, let docID = state.docID, let row = state.rows.first(where: { $0.id == id }),
              let next = button.buttonChanges([row]).first else { return nil }
        var post = DatabasePost(kind: .dbRows, docID: docID, rows: [next])
        post.editsOnly = true
        post.changed = [row.id.uuidString: next.cells(changedFrom: row)]
        return await send(post) ? next : nil
    }

    /// Opens the next sheet once the one closing has gone.
    func later(_ open: @escaping () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            open()
        }
    }

    func save(form: DBForm) async -> Bool {
        guard canEdit, let docID = state.docID else { return false }
        return await send(DatabasePost(kind: .dbForm, docID: docID, form: form))
    }

    /// Sends one response. Nil when it went; otherwise what to tell the person.
    func respond(to form: DBForm, with values: [String: String], rowID: UUID = UUID()) async -> String? {
        guard canComment, let docID = state.docID, let schema = state.schema else {
            return "You can’t respond to this form."
        }
        let id = rowID
        guard let row = form.row(from: values, id: id, order: state.nextOrder, schema: schema) else {
            return "Check the required fields and try again."
        }
        let fields = Set(form.fields.map { $0.property.uuidString })
        let post = DatabasePost(kind: .dbResponse, docID: docID, rowID: id, formID: form.id,
                                values: values.filter { fields.contains($0.key) })
        guard await send(post) else { return "Your answers are still on this phone. Check your connection and retry." }
        lastResponse = row
        return nil
    }

    /// Moves one answer sent through a public link into the encrypted database, then deletes the server copy.
    /// The row's ID is the answer's own ID, so importing the same answer twice (from two paths, two devices or a
    /// retry after a failed delete) makes only one row. An answer that doesn't fit the form now is kept on the
    /// server for the publisher to look at, never deleted unseen.
    func importPublic(_ answer: PublicFormAnswer, into form: DBForm) async -> PublicImport {
        guard canEdit, let publishing, let schema = state.schema else { return .failed }
        guard let docID = state.docID, let live = state.forms.first(where: { $0.id == form.id }) else { return .failed }
        guard let row = live.publicRow(answer, order: state.nextOrder, schema: schema) else { return .unfit }
        if !state.rows.contains(where: { $0.id == answer.id }) {
            guard state.rows.count < DBLimits.rows else { return .failed }
            // An editor can import an already collected row even when member responses are closed.
            let change = DatabasePost(kind: .dbRow, docID: docID, row: row, formID: live.id)
            guard await send(change), state.rows.contains(where: { $0.id == answer.id }) else { return .failed }
        }
        do { try await publishing.service.deleteAnswer(answer.id) } catch { return .failed }
        return .added
    }

    /// Keeps the public copy of a form's questions in step with the form and its properties.
    /// Decision A7 (X31): losing the last question pauses the link ("This form is closed").
    @discardableResult
    func syncPublic(_ form: DBForm) async -> PublicFormStatus? {
        guard canEdit, let publishing, let schema = state.schema else { return nil }
        do {
            guard let status = try await publishing.service.form(form.id), status.mine else { return nil }
            let questions = PublicFormSheet.questions(form, schema)
            if questions.isEmpty {
                if status.accepting { try await publishing.service.pauseForm(form.id) }
            } else {
                try await publishing.service.updateForm(form.id, title: PublicFormSheet.cleanTitle(form.title),
                                                        groupName: PublicFormSheet.cleanGroup(publishing.groupName(room)),
                                                        questions: questions, accepting: status.shouldAccept(formOpen: form.accepting))
            }
            return status
        } catch {
            errorMessage = "Couldn’t update the public form. Open its link settings to try again."
            return nil
        }
    }

    /// On open and whenever a form or the properties change, the publisher's phone updates the public questions
    /// and adds waiting answers, so plaintext sits on the server only briefly.
    func importAllPublic() async {
        guard canEdit, let publishing, !isClosed, !isVoided, !importingPublic else { return }
        importingPublic = true
        defer { importingPublic = false }
        for form in state.forms {
            guard let status = await syncPublic(form) else { continue }
            guard (status.waiting ?? 0) > 0, let answers = try? await publishing.service.waitingAnswers(form.id) else { continue }
            for answer in answers {
                if await importPublic(answer, into: form) == .failed { break }
            }
        }
    }

    func save(row action: DatabaseRowEditor.Action) async -> Bool {
        guard canEdit, let docID = state.docID else { return false }
        switch action {
        case .save(var row, let original):
            // Everyone's phone refuses a row past the limit, so it's never sent.
            guard state.rows.count < DBLimits.rows || state.rows.contains(where: { $0.id == row.id }) else {
                errorMessage = "This database is full. It holds \(DBLimits.rows.formatted()) rows."
                return false
            }
            // Values of properties that were removed go, so they never count against the row's limits.
            let kept = Set(properties.map(\.id.uuidString))
            row.values = row.values.filter { kept.contains($0.key) }
            var post = DatabasePost(kind: .dbRow, docID: docID, row: row)
            if let original, state.rows.contains(where: { $0.id == row.id }) {
                let cells = row.cells(changedFrom: original.keeping(kept))
                if cells.isEmpty { return true }
                post.changed = [row.id.uuidString: cells]
            }
            return await send(post)
        case .remove(let id): return await send(DatabasePost(kind: .dbRemoveRow, docID: docID, rowID: id))
        }
    }

    func saveProperties(_ next: [DBProperty]) async -> Bool {
        guard canEdit, let docID = state.docID, var schema = state.schema else { return false }
        schema.properties = next
        let ok = await send(DatabasePost(kind: .dbSchema, docID: docID, schema: schema))
        if ok { current = current.droppingMissing(next) }
        return ok
    }

    func save(view: DBView, shared: Bool) async -> Bool {
        if shared {
            var view = view
            // Everyone in the database has the version it replaces.
            if wasForEveryone(view) { view.wasForEveryone = true }
            guard await sendToEditors(view) else { return false }
            personal.removeAll { $0.id == view.id }
            current = view
            savedID = view.id
        } else {
            guard let personalAccount, personalAccount == SharedContainer.signedInAccount else { return false }
            var view = view
            // A shared view saved only for yourself becomes your own copy.
            if sharedViews.contains(where: { $0.id == view.id }) { view.id = UUID() }
            view.wasForEveryone = nil
            if let index = personal.firstIndex(where: { $0.id == view.id }) { personal[index] = view } else { personal.append(view) }
            current = view
            savedID = view.id
        }
        storePersonal()
        return true
    }

    func remove(view: DBView) async {
        if personal.contains(where: { $0.id == view.id }) {
            personal.removeAll { $0.id == view.id }
            storePersonal()
        } else if let docID = state.docID {
            // The database's own room first: one still there would be moved to the editors' room again.
            if state.schema?.views.contains(where: { $0.id == view.id }) == true {
                guard await send(DatabasePost(kind: .dbRemoveView, docID: docID, viewID: view.id)) else { return }
            }
            if editorList.contains(where: { $0.id == view.id }) {
                guard await removeFromEditors(view) else { return }
            }
        }
        resetView()
    }

    func resetView() {
        let next = Self.firstView(canEdit: canEdit, shared: sharedViews, personal: personal)
        current = next ?? DBView(name: "All rows")
        savedID = next?.id
    }

    // MARK: - The person's own views and place

    static func personalKey(_ docID: UUID, account: String) -> String { "database.views.\(account).\(docID.uuidString)" }

    /// The plain views earlier versions kept, moving any from before accounts to this one.
    static func loadPersonal(_ docID: UUID, account: String?, defaults: UserDefaults = .standard) -> [DBView] {
        DatabasePersonal.load(docID, account: account, book: nil, defaults: defaults).views
    }

    func storePersonal() {
        mine.keep(views: personal)
        keepMine()
    }

    /// Remembers the view on screen, so the database opens on it again.
    func keepPlace() {
        // A made-up database leaves nothing behind.
        guard state.isComplete, !accessLost, samplePage == nil else { return }
        if let last = mine.last, last.current == current, last.savedID == savedID { return }
        mine.last = DatabasePersonal.Place(current: current, savedID: savedID, asEditor: canEdit, edited: current != saved, at: Date())
        keepMine()
    }

    func setHidden(_ columns: Set<String>) {
        mine.hidden = DatabasePersonal.Hidden(columns: columns.sorted(), at: Date())
        keepMine()
    }

    var hiddenColumns: Set<String> { Set(mine.hidden?.columns ?? []) }

    private func keepMine() {
        guard let docID = state.docID, let personalAccount, personalAccount == SharedContainer.signedInAccount,
              let book = DatabaseAutomations.shared.rulesBook else { return }
        let value = mine
        Task { try? await book.keep(docID, value) }
    }

    /// The view a database opens on: the last one, else the first saved.
    static func openingView(canEdit: Bool, shared: [DBView], mine: DatabasePersonal, properties: [DBProperty]) -> (DBView, UUID?) {
        if let last = mine.last, canEdit || !last.asEditor {
            // A saved view left as it was follows changes made to it since.
            if !last.edited, let now = ((canEdit ? shared : []) + mine.views).first(where: { $0.id == last.savedID }) {
                return (now.droppingMissing(properties), now.id)
            }
            return (last.current.droppingMissing(properties), last.savedID)
        }
        let first = firstView(canEdit: canEdit, shared: shared, personal: mine.views)
        return (first ?? DBView(name: "All rows"), first?.id)
    }
}

extension DBRow {
    func keeping(_ properties: Set<String>) -> DBRow {
        var row = self
        row.values = values.filter { properties.contains($0.key) }
        return row
    }
}

extension DBView {
    /// The view without filters, sorting or grouping on properties that were removed.
    func droppingMissing(_ properties: [DBProperty]) -> DBView {
        let ids = Set(properties.map(\.id))
        var copy = self
        copy.filters.removeAll { !ids.contains($0.property) }
        if let sort, !ids.contains(sort.property) { copy.sort = nil }
        if let groupBy, !ids.contains(groupBy) { copy.groupBy = nil }
        if let dateProperty, !ids.contains(dateProperty) { copy.dateProperty = nil }
        if let startProperty, !ids.contains(startProperty) { copy.startProperty = nil }
        return copy
    }
}

extension View {
    @ViewBuilder
    func addButtonIf(_ shown: Bool, _ title: String, action: @escaping () -> Void) -> some View {
        if shown { addButton(title, action: action) } else { self }
    }
}
