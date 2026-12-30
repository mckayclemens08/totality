import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// The Docs tab inside a group: lists readable encrypted docs and lists, handles host creation,
/// encrypted file uploads, and opens each item via `GroupDocHosting`.
struct GroupDocsView: View {
    @Bindable var model: GroupsModel
    let group: Group

    @State private var showingNew = false
    @State private var pendingKind: PendingKind?
    private struct PendingKind: Identifiable {
        let kind: GroupDocKind
        var id: String { kind.rawValue }
    }
    @State private var draftTitle = ""
    @State private var creatingDoc = false
    @State private var pendingFilePick = false
    @State private var pickingFile = false
    @State private var pendingFolderPick = false
    @State private var pickingFolder = false
    /// A folder that's been read and is waiting for a yes.
    @State private var chosenFolder: GroupFolder?
    /// The same while the sheet it came from is still closing.
    @State private var folderToAsk: GroupFolder?
    @State private var readingFolder = false
    /// The folder that's open, outermost first.
    @State private var path: [String] = []
    @State private var pendingReaderPick = false
    @State private var pickingFromReader = false
    @State private var openedDoc: OpenedGroupDoc?
    @State private var openError: String?
    @State private var showingAccess = false
    @State private var requests: [GroupDocAccessRequest] = []
    /// What this account asked to see and hasn't been let into.
    @State private var ownRequests: [GroupDocOwnRequest] = []
    /// The rows chosen to be removed, while choosing. Nil otherwise.
    @State private var chosen: Set<String>?
    /// What's being asked about before it's removed.
    @State private var toRemove: Removal?
    /// The same while the doc it came from is still closing.
    @State private var removeAfterClosing: [GroupDocRowItem] = []
    /// A folder whose access is being looked at.
    @State private var folderAccess: GroupDoc?
    /// Who took what's open out of the group.
    @State private var removedBy: String?

    private struct Removal {
        let rows: [GroupDocRowItem]
        /// The folder, or how many.
        let name: String
        let title: String
        let detail: String
        let button: String
    }

    private struct OpenedGroupDoc: Identifiable {
        let doc: GroupDoc
        let replay: GroupDocReplay
        let accessLevel: Int
        /// The one file that's open, when the doc is a whole folder.
        var file: UUID?
        var id: String { file.map { "\(doc.room)/\($0.uuidString)" } ?? doc.room }
    }

    /// What this screen has posted to the open doc, and what's still on its way.
    @State private var postsSent = 0
    @State private var postsUnderway = 0

    private var canCreate: Bool {
        model.canCreateDocs(in: group)
    }

    private var listState: GroupDocsListState {
        model.shownDocsState(of: group)
    }

    var body: some View {
        let theme = Theme.current
        // Part of the group's own page, which does the scrolling, as every other tab is.
        VStack(alignment: .leading, spacing: Space.s4) {
            ForEach(requests) { request in
                requestCard(request)
            }

            GroupUploadCard(model: model, group: group)
            ForEach(model.docRemovals[group.room] ?? []) { removal in removalCard(removal) }
            if readingFolder { LoadingCard("Folder", status: "Reading") }

            if let openError {
                Text(openError)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
            }

            switch listState {
            case .loading:
                if let rows = model.docsArriving[group.room], !rows.isEmpty { rowList(rows) }
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    ProgressView("Loading documents…")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Space.s6)

            case .error(let message):
                ProblemCard("Couldn’t load documents", systemImage: "exclamationmark.triangle", detail: message) {
                    HeaderPill("Try again", isProminent: true) {
                        Task { await model.loadDocs(in: group) }
                    }
                }

            case .empty where !ownRequests.isEmpty:
                EmptyView()

            case .empty:
                EmptyCard("No documents yet", systemImage: "doc.text") {
                    if canCreate {
                        HeaderPill("New document", isProminent: true) { showingNew = true }
                    }
                }

            case .ready(let rows):
                rowList(model.shownRows(rows, in: group))
            }
            if path.isEmpty, chosen == nil { ForEach(ownRequests) { ownRequestRow($0) } }
        }
        .offersAdd("New document", isShown: canCreate && listState != .empty && chosen == nil && undoable == nil) { showingNew = true }
        .offersBar(barID) { bar }
        .confirmsPermanentDelete($toRemove, title: \.title, detail: { $0.detail }, button: toRemove?.button ?? "Remove") { removal in
            chosen = nil
            openError = model.removeDocs(removal.rows, titled: removal.name, canUndo: false, in: group)
        }
        .sheet(item: $folderAccess) { doc in
            NavigationStack {
                DocumentAccessView(model: model, group: model.group(group.room) ?? group, doc: doc, isFolder: true)
            }
        }
        .onChange(of: path) { chosen = nil }
        .task(id: "\(group.room) \(model.isSaved(group))") {
            model.ensureDocPoolTopUp(in: group)
            await model.loadDocs(in: group)
            await openLinkedDoc()
        }
        .task(id: listedDocChanges) {
            // Several posts at once, as when a long doc arrives, make one read.
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil, model.docsLoadState[group.room]?.isRead == true else { return }
            await model.loadChangedDocs(in: group)
        }
        .task(id: model.privateMessageRevision) {
            requests = await model.reviewableRequests(in: group)
            ownRequests = await model.ownDocRequests(in: group)
        }
        .onChange(of: model.documentDraft?.room, initial: true) {
            guard let draft = model.documentDraft, draft.room == group.room else { return }
            model.documentDraft = nil
            guard canCreate else { return }
            draftTitle = draft.title
            pendingKind = PendingKind(kind: .reader)
        }
        .onChange(of: model.openingDoc) {
            Task { await openLinkedDoc() }
        }
        .onChange(of: model.group(group.room)?.members) {
            guard let live = model.group(group.room) else {
                openedDoc = nil
                model.docsLoadState[group.room] = nil
                return
            }
            if model.ownRole(in: live) == nil {
                openedDoc = nil
                model.docsLoadState[group.room] = nil
            }
        }
        .sheet(isPresented: $showingNew, onDismiss: {
            if pendingFilePick {
                pendingFilePick = false
                pickingFile = true
            }
            if pendingFolderPick {
                pendingFolderPick = false
                pickingFolder = true
            }
            if pendingReaderPick {
                pendingReaderPick = false
                pickingFromReader = true
            }
        }) {
            newSheet
        }
        .sheet(item: $pendingKind) { pending in
            titlePromptSheet(for: pending.kind)
        }
        .sheet(item: $openedDoc, onDismiss: {
            showingAccess = false
            removedBy = nil
            remove(removeAfterClosing)
            removeAfterClosing = []
            Task {
                await model.loadDocs(in: group)
                requests = await model.reviewableRequests(in: group)
                ownRequests = await model.ownDocRequests(in: group)
            }
        }) { opened in
            openedSheet(opened)
        }
        .sheet(isPresented: $pickingFromReader, onDismiss: {
            chosenFolder = folderToAsk
            folderToAsk = nil
        }) {
            if let source = model.readerAttachments {
                // It carries on in the Docs page, where its progress shows.
                ReaderFileSheet("Add from Reader", action: "Add", source: source, onPickFolder: { place in
                    await choose({ try await GroupFolder.reading(place, from: source) }, then: { folderToAsk = $0 })
                }) { item in
                    model.startReaderUpload(item, source: source, in: group)
                }
            }
        }
        .picksFiles(isPresented: $pickingFolder, types: [.folder]) { urls in
            guard let url = urls.first else { return }
            Task {
                readingFolder = true
                defer { readingFolder = false }
                openError = await choose({ try await GroupFolder.reading(url) }, then: { chosenFolder = $0 })
            }
        }
        .confirmationDialog(
            chosenFolder.map { "Add \($0.files.count == 1 ? "1 file" : "\($0.files.count) files") to \(group.name)?" } ?? "",
            isPresented: Binding(get: { chosenFolder != nil }, set: { if !$0 { chosenFolder = nil } }),
            titleVisibility: .visible, presenting: chosenFolder
        ) { folder in
            Button("Add \(folder.name)") { model.addFolder(folder, to: group) }
        } message: { folder in
            Text((folder.known == 0 ? "" : folder.known == 1 ? "Leaves out 1 with a name that’s already here. " : "Leaves out \(folder.known) with names that are already here. ")
                 + "People get the access this group gives to new docs. Keep Totality open until it’s done.")
        }
        .picksFiles(isPresented: $pickingFile) { urls in
            if let url = urls.first { model.startFileUpload(url, in: group) }
        }
    }

    private func rowList(_ rows: [GroupDocRowItem]) -> some View {
        let theme = Theme.current
        let shown = GroupDocFolder.contents(of: path, in: rows)
        return LazyVStack(alignment: .leading, spacing: Space.s3) {
            if chosen != nil {
                choosingHeader(shown)
            } else if let name = path.last {
                HStack(spacing: Space.s3) {
                    HeaderButton("Back to \(path.dropLast().last ?? "all documents")", systemImage: "chevron.left") { path.removeLast() }
                    Text(name)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            ForEach(shown.folders) { folder in
                let inside = rows.filter { $0.preview.folder.starts(with: folder.path) }
                let note = folder.count == 1 ? "1 file" : "\(folder.count) files"
                if chosen != nil {
                    choice(folder.name, systemImage: "folder", note: note, of: inside)
                } else {
                    Button { path = folder.path } label: { GroupPageRow(folder.name, systemImage: "folder", note: note) }
                        .buttonStyle(SoftPress())
                        .accessibilityElement(children: .combine)
                        .contextMenu { folderMenu(folder, inside) }
                }
            }
            ForEach(shown.docs) { row in
                docRow(row)
            }
        }
        .onChange(of: shown.folders.isEmpty && shown.docs.isEmpty) { _, isEmpty in
            // The last of it was taken away.
            if isEmpty { path = [] }
        }
    }

    /// Reads a folder and asks before anything is added. What's wrong with it, or nil.
    private func choose(_ read: () async throws -> GroupFolder, then ask: (GroupFolder) -> Void) async -> String? {
        do {
            let whole = try await read()
            // Only a full list says what's here already.
            if model.docsLoadState[group.room]?.isRead != true { await model.loadDocs(in: group) }
            guard model.docsLoadState[group.room]?.isRead == true else { return "This group’s documents couldn’t be checked. Try again." }
            let folder = model.withoutKnown(whole, in: group)
            guard !Task.isCancelled else { return nil }
            guard !folder.files.isEmpty else { return "Everything in \(folder.name) is already here, going by name." }
            ask(folder)
            return nil
        } catch GroupFolder.Problem.empty {
            return "There’s nothing in this folder to add."
        } catch {
            return "This folder couldn’t be read. Try again."
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func docRow(_ row: GroupDocRowItem) -> some View {
        let theme = Theme.current
        if row.canRetryIncomplete {
            HStack(spacing: Space.s3) {
                Image(systemName: row.kind.systemImage)
                    .font(Typeface.title)
                    .foregroundStyle(theme.accent.color)
                    .fixedIcon()
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)

                Text("Couldn’t finish this doc")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)

                Spacer(minLength: 0)

                HeaderPill("Try again", isProminent: true) {
                    Task { await retryIncomplete(row.doc) }
                }
                .disabled(model.isWorking)
            }
            .itemCard()
        } else if let problem = row.problem {
            HStack(spacing: Space.s3) {
                Image(systemName: "exclamationmark.triangle")
                    .font(Typeface.title)
                    .foregroundStyle(theme.danger.color)
                    .fixedIcon()
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(row.title)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(problem)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.danger.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .itemCard()
        } else if chosen != nil {
            choice(row.title, systemImage: row.kind.systemImage, note: row.restricted ? "Restricted" : nil, of: [row])
        } else {
            Button {
                Task { await open(row) }
            } label: {
                GroupPageRow(row.title, systemImage: row.kind.systemImage,
                             note: row.asked.map { "Getting this doc, asked \(GroupDocDay.text($0))" } ?? (row.restricted ? "Restricted" : nil))
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            .contextMenu {
                Button("Open", systemImage: row.kind.systemImage) { Task { await open(row) } }
                if let link = model.link(to: row.doc, file: row.file, in: group) {
                    Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
                }
                if GroupsModel.canRemove(row) {
                    if isListed { Button("Select", systemImage: "checkmark.circle") { chosen = [row.id] } }
                    Button("Remove from group", systemImage: "minus.circle", role: .destructive) { remove([row]) }
                }
            }
        }
    }

    /// A doc that can't be read has no name here; its link sheet says where the request stands.
    private func ownRequestRow(_ request: GroupDocOwnRequest) -> some View {
        Button {
            model.linkedDoc = GroupDocLink(group: group.room, doc: request.room)
        } label: {
            GroupPageRow("Restricted doc", systemImage: "lock", note: request.declined.map {
                "@\($0.by) declined, \(GroupDocDay.text($0.date))"
            } ?? request.asked.map { "Asked \(GroupDocDay.text($0))" } ?? "Request sent")
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Removing

    @ViewBuilder
    private func folderMenu(_ folder: GroupDocFolder, _ inside: [GroupDocRowItem]) -> some View {
        Button("Open", systemImage: "folder") { path = folder.path }
        // A folder that is one doc has a link and access of its own.
        if folder.path.count == 1, let row = inside.first, row.file != nil, inside.allSatisfy({ $0.doc.room == row.doc.room }) {
            if let link = model.link(to: row.doc, in: group) {
                Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
            }
            if model.canManageAccess(of: row.doc, in: model.group(group.room) ?? group, accessLevel: row.accessLevel) {
                Button("Folder access", systemImage: "person.2") { folderAccess = row.doc }
            }
        }
        if !inside.isEmpty, inside.allSatisfy(GroupsModel.canRemove) {
            if isListed { Button("Select", systemImage: "checkmark.circle") { chosen = Set(inside.map(\.id)) } }
            Button("Remove from group", systemImage: "minus.circle", role: .destructive) { ask(inside, folder: folder.name) }
        }
    }

    /// "14 files", or "3 items" when they aren't all files of a folder.
    private static func count(_ rows: [GroupDocRowItem]) -> String {
        let noun = rows.allSatisfy { !$0.preview.folder.isEmpty } ? "file" : "item"
        return rows.count == 1 ? "1 \(noun)" : "\(rows.count) \(noun)s"
    }

    private static let keptCopies = "Copies people saved stay with them."

    /// One goes right away, with a few seconds to undo it.
    private func remove(_ rows: [GroupDocRowItem]) {
        guard let row = rows.first else { return }
        openError = model.removeDocs(rows, titled: row.title, canUndo: true, in: group)
    }

    private func ask(_ rows: [GroupDocRowItem], folder: String? = nil) {
        let count = Self.count(rows)
        if let folder {
            toRemove = Removal(
                rows: rows, name: folder, title: "Remove \(folder)?",
                detail: "\(rows.count == 1 ? "The 1 file in it is" : "All \(count) in it are") removed for everyone in \(group.name). \(Self.keptCopies)",
                button: "Remove \(count)"
            )
        } else {
            toRemove = Removal(
                rows: rows, name: count, title: "Remove \(count)?",
                detail: "\(rows.count == 1 ? "It’s" : "They’re") removed for everyone in \(group.name). \(Self.keptCopies)", button: "Remove"
            )
        }
    }

    private func choosingHeader(_ shown: (folders: [GroupDocFolder], docs: [GroupDocRowItem])) -> some View {
        // What could be ticked here one by one, so a folder with something that has to stay isn't half chosen.
        let rows = shown.docs.filter(GroupsModel.canRemove) + shown.folders.flatMap { folder in
            let inside = listedRows.filter { $0.preview.folder.starts(with: folder.path) }
            return inside.allSatisfy(GroupsModel.canRemove) ? inside : []
        }
        return HStack(spacing: Space.s3) {
            HeaderPill("Cancel") { chosen = nil }
            Text("\(chosen?.count ?? 0) selected")
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.textPrimary.color)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            HeaderPill("All") { chosen = Set(rows.map(\.id)) }
        }
    }

    /// All of them are here to choose from.
    private var isListed: Bool { if case .ready = listState { true } else { false } }

    private var listedRows: [GroupDocRowItem] {
        if case .ready(let rows) = listState { model.shownRows(rows, in: group) } else { [] }
    }

    /// A row while choosing. A folder stands for everything in it.
    private func choice(_ title: String, systemImage: String, note: String?, of rows: [GroupDocRowItem]) -> some View {
        let ids = Set(rows.map(\.id)), isOn = !ids.isEmpty && ids.isSubset(of: chosen ?? []), isAllowed = rows.allSatisfy(GroupsModel.canRemove)
        return Button {
            if isOn { chosen?.subtract(ids) } else { chosen?.formUnion(ids) }
        } label: {
            GroupPageRow(title, systemImage: systemImage, note: note, isChosen: isOn)
        }
        .buttonStyle(SoftPress())
        .disabled(!isAllowed)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The last one that can still be undone.
    private var undoable: GroupDocRemoval? { model.docRemovals[group.room]?.last { $0.until != nil } }

    private var barID: String? {
        if let chosen { return chosen.isEmpty ? nil : "chosen \(chosen.count)" }
        return undoable.map { "undo \($0.id)" }
    }

    @ViewBuilder
    private var bar: some View {
        if let chosen {
            let rows = listedRows.filter { chosen.contains($0.id) }
            HeaderPill("Remove \(Self.count(rows))", expands: true, isDestructive: true) {
                if rows.count == 1 {
                    self.chosen = nil
                    remove(rows)
                } else {
                    ask(rows)
                }
            }
            .background(.regularMaterial, in: Capsule())
        } else if let removal = undoable {
            UndoBar("\(removal.title) removed", until: removal.until) { model.undoRemoval(removal.id, in: group) }
        }
    }

    @ViewBuilder
    private func removalCard(_ removal: GroupDocRemoval) -> some View {
        let theme = Theme.current
        if let problem = removal.problem {
            ProblemCard("Couldn’t remove \(removal.title)", systemImage: "exclamationmark.triangle", detail: problem) {
                HStack(spacing: Space.s2) {
                    HeaderPill("Try again", isProminent: true) { model.retryRemoval(removal.id, in: group) }
                    HeaderPill("Dismiss") { model.endRemoval(removal.id, in: group) }
                }
            }
        } else if removal.isRunning, Set(removal.left.map(\.doc.room)).count > 1 {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Removing \(removal.title)")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                ProgressView(value: Double(removal.done) / Double(max(removal.total, 1)))
                    .tint(theme.accent.color)
                Text("\(removal.done) of \(removal.total)")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
            }
            .itemCard()
        }
    }

    /// What's open was taken out of the group. Says who did it, unless it was this person.
    private func closeRemoved(_ opened: OpenedGroupDoc) async {
        let who = await model.remover(of: opened.doc, file: opened.file, in: model.group(group.room) ?? group)
        guard !Task.isCancelled, openedDoc?.id == opened.id else { return }
        if let who, who.lowercased() != model.ownUsername?.lowercased() { removedBy = who } else { openedDoc = nil }
    }

    // MARK: - New in <group name> Sheet

    private var newSheet: some View {
        let theme = Theme.current
        let hasPool = model.hasAvailablePoolRoom(in: group)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !hasPool {
                        Text(GroupsModel.poolEmptyMessage)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .itemCard()
                    }

                    newOptionRow(
                        title: "Document",
                        subtitle: "Start a Reader doc",
                        systemImage: "doc.text",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .reader)
                    }

                    newOptionRow(
                        title: "List",
                        subtitle: "Track tasks",
                        systemImage: "checklist",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .list)
                    }

                    newOptionRow(
                        title: "Database",
                        subtitle: "Rows and views",
                        systemImage: "tablecells",
                        disabled: !hasPool
                    ) {
                        showingNew = false
                        draftTitle = ""
                        pendingKind = PendingKind(kind: .database)
                    }

                    newOptionRow(
                        title: "Upload",
                        subtitle: "Choose a file",
                        systemImage: "arrow.up.doc",
                        disabled: !hasPool
                    ) {
                        pendingFilePick = true
                        showingNew = false
                    }

                    newOptionRow(
                        title: "Upload folder",
                        subtitle: "Choose a folder",
                        systemImage: "folder",
                        disabled: !hasPool
                    ) {
                        pendingFolderPick = true
                        showingNew = false
                    }

                    if model.readerAttachments != nil {
                        newOptionRow(
                            title: "From Reader",
                            subtitle: "A book, file or folder",
                            systemImage: "book",
                            disabled: !hasPool
                        ) {
                            pendingReaderPick = true
                            showingNew = false
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("New in \(group.name)", close: "Cancel", onClose: { showingNew = false })
        }
        // Six choices don't fit in half a screen.
        .halfSheet(false, selection: .constant(.large))
    }

    private func newOptionRow(
        title: String,
        subtitle: String,
        systemImage: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.title)
                    .foregroundStyle(disabled ? theme.textTertiary.color : theme.accent.color)
                    .fixedIcon()
                    .frame(width: Space.s6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(disabled ? theme.textTertiary.color : theme.textPrimary.color)
                    Text(subtitle)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .itemCard()
        }
        .buttonStyle(SoftPress())
        .disabled(disabled)
    }

    private func titlePromptSheet(for kind: GroupDocKind) -> some View {
        let heading = kind.newHeading
        return NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                TextField("", text: $draftTitle, prompt: placeholder("Title"))
                    .font(Typeface.body)
                    .raisedField()
                    .disabled(creatingDoc)
                Spacer()
            }
            .padding(Space.s4)
            .background(Backdrop())
            .sheetHeader(heading, close: "Cancel", isCloseDisabled: creatingDoc, onClose: { pendingKind = nil }) {
                if creatingDoc {
                    ProgressView()
                } else {
                    HeaderPill("Create", isProminent: true) {
                        Task { await createAndOpen(kind: kind) }
                    }
                }
            }
        }
        .interactiveDismissDisabled(creatingDoc)
        .halfSheet()
    }

    /// The docs here, and how much others have posted in each since the app opened.
    private var listedDocChanges: [String: Int] {
        Dictionary(model.docs(of: model.group(group.room) ?? group).map { ($0.room, model.docChanges[$0.room] ?? 0) }, uniquingKeysWith: max)
    }

    /// Reads the open doc again after someone else posts in it. A read that overlaps a post from here could
    /// miss that post, so it's read again rather than shown.
    private func refreshOpened(_ room: String) async {
        guard model.docChanges[room] != nil, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
        while !Task.isCancelled, let opened = openedDoc, opened.doc.room == room {
            let sent = postsSent
            let live: (state: GroupDocRoomState, accessLevel: Int)
            do {
                live = try await model.openDocState(opened.doc, in: model.group(group.room) ?? group)
            } catch SharedRoomError.notAllowed {
                // Taken away from this person, or from everyone, so it closes here.
                await closeRemoved(opened)
                return
            } catch { return }
            guard !Task.isCancelled else { return }
            if sent == postsSent, postsUnderway == 0 {
                guard openedDoc?.doc.room == room else { return }
                if let file = opened.file, host(opened.doc)?.files(room: room, replay: live.state.replay)?.contains(where: { $0.id == file }) != true {
                    // Taken out of its folder.
                    await closeRemoved(opened)
                    return
                }
                openedDoc = OpenedGroupDoc(doc: opened.doc, replay: live.state.replay, accessLevel: live.accessLevel, file: opened.file)
                return
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    private func sending(_ post: () async throws -> Void) async throws {
        postsUnderway += 1
        postsSent += 1
        defer { postsUnderway -= 1 }
        try await post()
    }

    // MARK: - Doc Host Dispatch

    /// What the open doc is. Its own name is at the top of the page itself.
    private static func kindName(_ kind: GroupDocKind?) -> String {
        switch kind {
        case .list?: "List"
        case .database?: "Database"
        default: "Doc"
        }
    }

    private func host(_ doc: GroupDoc) -> (any GroupDocHosting)? { doc.docKind.flatMap { model.docHosts[$0] } }

    /// A folder's files share one access, so it says that's what is being changed.
    private func accessName(_ opened: OpenedGroupDoc) -> String { "Who can open it" }

    private func isFolder(_ opened: OpenedGroupDoc) -> Bool {
        host(opened.doc)?.files(room: opened.doc.room, replay: opened.replay) != nil
    }

    @ViewBuilder
    private func openedMenu(_ opened: OpenedGroupDoc) -> some View {
        if let link = model.link(to: opened.doc, file: opened.file, in: group) {
            Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
        }
        if model.canManageAccess(of: opened.doc, in: model.group(group.room) ?? group, accessLevel: opened.accessLevel) {
            Button(accessName(opened), systemImage: "person.2") { showingAccess = true }
        }
        if let row = listedRows.first(where: { $0.id == opened.id }), GroupsModel.canRemove(row) {
            removeButton(row)
        }
    }

    private func removeButton(_ row: GroupDocRowItem) -> some View {
        Button("Remove from group", systemImage: "minus.circle", role: .destructive) {
            // Undo is on the list, so this closes first.
            removeAfterClosing = [row]
            openedDoc = nil
        }
    }

    private func openedSheet(_ opened: OpenedGroupDoc) -> some View {
        let fills = opened.file != nil || host(opened.doc)?.fillsPage(room: opened.doc.room, replay: opened.replay) == true
        return NavigationStack {
            SwiftUI.Group {
                if let removedBy {
                    ScrollView {
                        EmptyCard("@\(removedBy) removed this", systemImage: "doc") {
                            HeaderPill("Back to Docs", isProminent: true) { openedDoc = nil }
                        }
                        .padding(Space.s4)
                    }
                    .background(Backdrop())
                    .sheetHeader(Self.kindName(opened.doc.docKind), close: "Done", onClose: { openedDoc = nil })
                } else if fills {
                    page(opened).environment(\.groupDocMenu, AnyView(openedMenu(opened)))
                } else {
                    page(opened).sheetHeader(Self.kindName(opened.doc.docKind), close: "Done", onClose: { openedDoc = nil }) {
                        if let link = model.link(to: opened.doc, in: group) {
                            HeaderMenu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
                        }
                        if model.canManageAccess(of: opened.doc, in: model.group(group.room) ?? group, accessLevel: opened.accessLevel) {
                            HeaderButton(accessName(opened), systemImage: "person.2") { showingAccess = true }
                        }
                        if let row = listedRows.first(where: { $0.id == opened.id }), GroupsModel.canRemove(row) {
                            HeaderMenu("More", systemImage: "ellipsis") { removeButton(row) }
                        }
                    }
                }
            }
            .task(id: model.docChanges[opened.doc.room]) { await refreshOpened(opened.doc.room) }
            .navigationDestination(isPresented: $showingAccess) {
                DocumentAccessView(model: model, group: model.group(group.room) ?? group, doc: opened.doc, isFolder: isFolder(opened),
                                   folderName: opened.file.flatMap { _ in listedRows.first { $0.id == opened.id }?.preview.folder.last })
            }
        }
    }

    @ViewBuilder
    private func page(_ opened: OpenedGroupDoc) -> some View {
        if let host = host(opened.doc) {
            let postMutation: GroupDocEventPoster = { payload in
                try await sending { try await model.postDocMutation(payload, in: opened.doc, group: group) }
            }
            let postComment: GroupDocCommentPoster = { payload in
                try await sending { try await model.postDocCommentPayload(payload, in: opened.doc, group: group) }
            }
            SwiftUI.Group {
                if let file = opened.file {
                    host.view(file: file, room: opened.doc.room, accessLevel: opened.accessLevel, replay: opened.replay,
                              postMutation: postMutation, postComment: postComment)
                } else {
                    host.view(room: opened.doc.room, accessLevel: opened.accessLevel, replay: opened.replay,
                              postMutation: postMutation, postComment: postComment)
                }
            }
            .environment(\.groupDocBlobDownloader) { location in
                try await model.downloadAttachment(from: location)
            }
            .environment(\.editorViews, model.editorViewsStore(for: opened.doc, accessLevel: opened.accessLevel, in: group))
        } else {
            ProblemCard(
                "Couldn’t open document",
                systemImage: "exclamationmark.triangle",
                detail: "This item’s viewer isn’t available right now."
            )
            .padding(Space.s4)
        }
    }

    private func open(_ row: GroupDocRowItem) async {
        let needsInternet = "This document needs the internet."
        guard !model.docNeedsInternet(in: group) else {
            openError = needsInternet
            return
        }
        do {
            openError = nil
            let live = try await model.openDocState(row.doc, in: group)
            openedDoc = OpenedGroupDoc(
                doc: row.doc,
                replay: live.state.replay,
                accessLevel: live.accessLevel,
                file: row.file
            )
        } catch {
            openError = model.docNeedsInternet(in: group) ? needsInternet : GroupsModel.describe(error)
        }
    }

    private func requestCard(_ request: GroupDocAccessRequest) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            MemberFace(request.username)
            Text("@\(request.username) asked for access")
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            HeaderPill("Review", isProminent: true) {
                Task { await review(request) }
            }
        }
        .itemCard()
    }

    private func review(_ request: GroupDocAccessRequest) async {
        guard let live = model.group(group.room),
              let doc = model.docs(of: live).first(where: { $0.room == request.room }) else { return }
        do {
            let opened = try await model.openDocState(doc, in: live)
            openedDoc = OpenedGroupDoc(doc: doc, replay: opened.state.replay, accessLevel: opened.accessLevel)
            showingAccess = true
        } catch {
            openError = GroupsModel.describe(error)
        }
    }

    /// Opens the doc a private link pointed at, once it's in this group's list.
    private func openLinkedDoc() async {
        guard let room = model.openingDoc, let live = model.group(group.room),
              let doc = model.docs(of: live).first(where: { $0.room == room }) else { return }
        model.openingDoc = nil
        let wanted = model.openingFile.flatMap { $0.doc == room ? $0.file : nil }
        model.openingFile = nil
        do {
            let opened = try await model.openDocState(doc, in: live)
            if let files = host(doc)?.files(room: room, replay: opened.state.replay) {
                // A folder is a place in the list, so that's what opens unless the link is to one of its files.
                guard let file = files.first(where: { $0.id == wanted }) else {
                    path = Array(GroupDocAttachment.shownFolder(files.first?.attachment.folder).prefix(1))
                    if wanted != nil { openError = "That file isn’t in this folder any more." }
                    return
                }
                path = GroupDocAttachment.shownFolder(file.attachment.folder)
                openedDoc = OpenedGroupDoc(doc: doc, replay: opened.state.replay, accessLevel: opened.accessLevel, file: file.id)
                return
            }
            openedDoc = OpenedGroupDoc(doc: doc, replay: opened.state.replay, accessLevel: opened.accessLevel)
        } catch {
            openError = GroupsModel.describe(error)
        }
    }

    private func retryIncomplete(_ doc: GroupDoc) async {
        openError = nil
        if let room = await model.retryIncompleteDoc(doc, in: group),
           let liveGroup = model.group(group.room),
           let liveDoc = model.docs(of: liveGroup).first(where: { $0.room == room }),
           let live = try? await model.openDocState(liveDoc, in: liveGroup) {
            openedDoc = OpenedGroupDoc(
                doc: liveDoc,
                replay: live.state.replay,
                accessLevel: live.accessLevel
            )
        } else if let notice = model.notice {
            openError = notice
        }
    }

    private func createAndOpen(kind: GroupDocKind) async {
        guard !creatingDoc else { return }
        creatingDoc = true
        defer { creatingDoc = false }
        openError = nil
        let title = draftTitle
        if let room = await model.createHostedDoc(kind: kind, title: title, in: group) {
            pendingKind = nil
            if let liveGroup = model.group(group.room),
               let doc = model.docs(of: liveGroup).first(where: { $0.room == room }),
               let live = try? await model.openDocState(doc, in: liveGroup) {
                openedDoc = OpenedGroupDoc(
                    doc: doc,
                    replay: live.state.replay,
                    accessLevel: live.accessLevel
                )
            }
        } else {
            openError = model.notice
            pendingKind = nil
        }
    }
}

extension GroupDocKind: Identifiable {
    public var id: String { rawValue }
}

/// A file on its way into a group's Docs, or one that didn't make it.
struct GroupUploadCard: View {
    let model: GroupsModel
    let group: Group

    var body: some View {
        if let folder = model.folderUploads[group.room] {
            folderCard(folder)
        } else if let state = model.docUploadState[group.room] {
            card(state)
        }
    }

    /// The whole folder, with the files on their way counted as far as they've got.
    @ViewBuilder
    private func folderCard(_ folder: GroupFolderUpload) -> some View {
        let theme = Theme.current
        let added = "\(folder.done) of \(folder.total) files added"
        VStack(alignment: .leading, spacing: Space.s3) {
            if folder.isRunning {
                Text("Adding \(folder.name)")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                ProgressView(value: folder.progress)
                    .tint(theme.accent.color)
                HStack(spacing: Space.s2) {
                    Text(folder.isWaiting ? "\(added). Waiting for a connection." : added)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    HeaderPill("Stop") { model.stopFolder(in: group) }
                }
            } else {
                Text("\(folder.name): \(added)")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(folder.problem ?? "Couldn’t read \(folder.unread.formatted())")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s2) {
                    if folder.problem != nil {
                        HeaderPill("Try again", isProminent: true) { model.retryFolder(in: group) }
                    }
                    HeaderPill("Dismiss") { model.stopFolder(in: group) }
                }
            }
        }
        .itemCard()
    }

    @ViewBuilder
    private func card(_ state: GroupDocUploadState) -> some View {
        let theme = Theme.current
        switch state {
        case .uploading(_, let filename, let progress):
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(spacing: Space.s3) {
                    Text("Uploading \(filename)")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(percent)%")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                }
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(theme.accent.color)
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    HeaderPill("Cancel upload") {
                        model.cancelUpload(in: group)
                    }
                    .disabled(progress >= 1)
                }
            }
            .itemCard()

        case .failed(_, let filename, _, _, _):
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("\(filename) couldn’t upload. The original is still on your phone.")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s2) {
                    HeaderPill("Try the upload again", isProminent: true) {
                        model.startRetryUpload(in: group)
                    }
                    HeaderPill("Dismiss") {
                        model.dismissUploadFailure(in: group)
                    }
                }
            }
            .itemCard()
        }
    }
}
