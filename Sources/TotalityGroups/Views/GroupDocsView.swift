import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// The Docs tab inside a group: lists readable encrypted docs and lists, handles host creation,
/// encrypted file uploads, and opens each item via `GroupDocHosting`.
struct GroupDocsView: View {
    @Bindable var model: GroupsModel
    let group: Group
    /// The folder that's open, outermost first. The group's page hides its own header while one is.
    @Binding var path: [String]
    /// The rows chosen, while choosing. Nil otherwise.
    @Binding var chosen: Set<String>?

    enum Filter: String, CaseIterable {
        case all = "All", wiki = "Wiki", files = "Files", lists = "Lists"

        func holds(_ kind: GroupDocKind) -> Bool {
            switch self {
            case .all: true
            case .wiki: false
            case .files: kind != .list && kind != .database
            case .lists: kind == .list || kind == .database
            }
        }
    }

    @State private var filter = Filter.all
    /// The Wiki's page that's open: its front page, or nil inside for the list of its pages.
    @Binding var wikiPage: WikiPagePlace?
    /// Whose access is being looked at.
    @State private var access: AccessTarget?
    @State private var pendingKind: PendingKind?
    private struct PendingKind: Identifiable {
        let kind: GroupDocKind
        var id: String { kind.rawValue }
    }
    @State private var draftTitle = ""
    @State private var creatingDoc = false
    @State private var pickingFiles = false
    /// A folder that's been read and is waiting for a yes.
    @State private var chosenFolder: GroupFolder?
    /// The same while the sheet it came from is still closing.
    @State private var folderToAsk: GroupFolder?
    @State private var writingToAsk: ReaderAttachment?
    @State private var chosenWriting: ReaderAttachment?
    @State private var readingFolder = false
    /// Files turned up in the folder being looked through.
    @State private var foundSoFar: Int?
    @State private var pickingFromReader = false
    @State private var openedDoc: OpenedGroupDoc?
    @State private var openError: String?
    @State private var updates = GroupUpdatesState()
    @State private var showingAccess = false
    @State private var showingDocComments = false
    @State private var requests: [GroupDocAccessRequest] = []
    /// What this account asked to see and hasn't been let into.
    @State private var ownRequests: [GroupDocOwnRequest] = []
    /// What's being asked about before it's removed.
    @State private var toRemove: Removal?
    /// The same while the doc it came from is still closing.
    @State private var removeAfterClosing: [GroupDocRowItem] = []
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

    private struct AccessTarget: Identifiable {
        let doc: GroupDoc
        let isFolder: Bool
        /// The folder the file is in, which its rule comes from.
        var folderName: String?
        var id: String { doc.room }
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

    #if DEBUG
    var directDocument = false
    #endif

    var body: some View {
        #if DEBUG
        if directDocument, let history = model.debugDocHistory,
           let notes = group.docs.first(where: { $0.room == "!sample-doc-notes:totality.app" }) {
            // The Home presenter already owns this sheet. Keep edits in the same
            // state as a document opened by tapping its row.
            openedSheet(openedDoc ?? OpenedGroupDoc(doc: notes, replay: .replay(history, owner: "mckay"), accessLevel: GroupsModel.sampleDocLevel(history)))
        } else {
            docsList
        }
        #else
        docsList
        #endif
    }

    @ViewBuilder private var docsList: some View {
        let theme = Theme.current
        // Part of the group's own page, which does the scrolling, as every other tab is.
        VStack(alignment: .leading, spacing: Space.s4) {
            if chosen != nil {
                choosingHeader(GroupDocFolder.contents(of: path, in: listedRows))
            } else if !path.isEmpty {
                folderHeader
            } else {
                FilterPills(Filter.allCases, selection: $filter) { $0.rawValue }
            }
            ForEach(requests) { request in
                requestCard(request)
            }

            GroupUploadCard(model: model, group: group)
            ForEach(model.docRemovals[group.room] ?? []) { removal in removalCard(removal) }
            if readingFolder { ProgressView("Reading folder").font(Typeface.callout).itemCard() }

            if let openError {
                Text(openError)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
            }

            if filter == .wiki, path.isEmpty, chosen == nil {
                WikiView(model: model, group: group, opened: $wikiPage)
            } else {
                switch listState {
                case .loading:
                    if let rows = model.docsArriving[group.room], !rows.isEmpty {
                        rowList(rows)
                    } else if showsWikiRow {
                        rowList([])
                    } else if ownRequests.isEmpty && requests.isEmpty {
                        PageShape(.list)
                    }

                case .error(let message):
                    if showsWikiRow { rowList([]) }
                    ProblemCard("Couldn’t load documents", systemImage: "exclamationmark.triangle", detail: message) {
                        HeaderPill("Try again", isProminent: true) {
                            Task { await model.loadDocs(in: group) }
                        }
                    }

                case .empty:
                    if showsWikiRow { rowList([]) }
                    if ownRequests.isEmpty {
                        EmptyCard("No documents yet", systemImage: "doc.text") {
                            if canCreate {
                                HeaderPill("New document", isProminent: true) { model.addingTo = group.room }
                            }
                        }
                    }

                case .ready(let rows):
                    rowList(model.shownRows(rows, in: group))
                }
                if path.isEmpty, chosen == nil, !ownRequests.isEmpty {
                    VStack(spacing: 0) { ForEach(ownRequests) { ownRequestRow($0) } }
                        .docsCard()
                }
            }
        }
        .offersBar(barID) { bar }
        .confirmsPermanentDelete($toRemove, title: \.title, detail: { $0.detail }, button: toRemove?.button ?? "Remove") { removal in
            chosen = nil
            openError = model.removeDocs(removal.rows, titled: removal.name, canUndo: false, in: group)
        }
        .sheet(item: $access) { target in
            NavigationStack {
                DocumentAccessView(model: model, group: model.group(group.room) ?? group, doc: target.doc,
                                   isFolder: target.isFolder, folderName: target.folderName, isSheet: true)
            }
            .presentationDetents([.fraction(0.68), .large])
            .presentationDragIndicator(.visible)
        }
        .onChange(of: path) { chosen = nil }
        .onChange(of: model.addRequest, initial: true) { take(model.addRequest) }
        .task(id: "\(group.room) \(model.isSaved(group))") {
            model.ensureDocPoolTopUp(in: group)
            await model.loadDocs(in: group)
            await openLinkedDoc()
            #if DEBUG
            showDebugPage()
            #endif
        }
        .task(id: listedDocChanges) {
            // Several posts at once, as when a long doc arrives, make one read.
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil, model.docsLoadState[group.room]?.isRead == true else { return }
            await model.loadChangedDocs(in: group)
        }
        .task(id: "\(listedDocChanges) \(path) \(model.folderUploads[group.room] == nil)") { await lookAtOriginals() }
        .sheet(item: $updates.sheet, onDismiss: { Task { await lookAtOriginals() } }) { updateSheet($0) }
        .alert(updates.notice ?? "", isPresented: Binding(get: { updates.notice != nil }, set: { if !$0 { updates.notice = nil } })) {
            Button("OK", role: .cancel) {}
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
        .sheet(item: $pendingKind) { pending in
            titlePromptSheet(for: pending.kind)
        }
        .sheet(item: openedBinding(isDatabase: false), onDismiss: openedClosed) { opened in
            openedSheet(opened)
        }
        // A database is a full page: it needs the whole width and height, and has its own back button.
        .pageCover(item: openedBinding(isDatabase: true), onDismiss: openedClosed) { opened in
            openedSheet(opened)
        }
        .sheet(isPresented: $pickingFromReader, onDismiss: {
            chosenFolder = folderToAsk
            folderToAsk = nil
            chosenWriting = writingToAsk
            writingToAsk = nil
        }) {
            if let source = model.readerAttachments {
                // It carries on in the Docs page, where its progress shows.
                ReaderFileSheet("From Reader", action: "Add", source: source, onPickFolder: { place in
                    foundSoFar = nil
                    defer { foundSoFar = nil }
                    return await choose({ try await GroupFolder.reading(place, from: source) { foundSoFar = $0 } },
                                        then: { folderToAsk = $0 })
                }, asksAboutWriting: true, foundSoFar: foundSoFar) { item in
                    // Your own writing asks first: a doc to edit together, or a PDF.
                    if item.makesPDF { writingToAsk = item } else { model.startReaderUpload(item, source: source, in: group) }
                }
            }
        }
        .sheet(item: $chosenWriting) { item in
            if let source = model.readerAttachments { GroupWritingChoice(model: model, item: item, source: source, group: group) }
        }
        .picksFiles(isPresented: $pickingFiles, types: [.item, .folder]) { urls in
            guard let url = urls.first else { return }
            guard url.hasDirectoryPath else {
                model.startFileUpload(url, in: group)
                return
            }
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
    }

    /// What the group's + asked Docs to do.
    private func take(_ request: GroupAddChoice?) {
        guard let request, canCreate else { return }
        model.addRequest = nil
        switch request {
        case .doc, .list, .database:
            draftTitle = ""
            pendingKind = PendingKind(kind: request == .doc ? .reader : request == .list ? .list : .database)
        case .files: pickingFiles = true
        case .reader: pickingFromReader = true
        case .channel, .event: break
        }
    }

    /// The Wiki's channels this person can open. No others are counted or named.
    private var wikiChannels: [GroupChannel] {
        model.shownChannels(of: group).filter { ($0.kind == .wiki || $0.kind == .adminWiki) && model.opens($0, in: group) }
    }

    private var showsWikiRow: Bool {
        path.isEmpty && chosen == nil && filter == .all && !wikiChannels.isEmpty
    }

    @ViewBuilder
    private var wikiRow: some View {
        let pages = wikiChannels.compactMap { model.shownWiki($0, in: group) }
        let count = pages.reduce(0) { $0 + $1.pages.count }
        let front = WikiPagePlace.front(of: wikiChannels, in: group, model: model)
        Button { wikiPage = front } label: {
            GroupDocCardRow(front.title, subtitle: count == 0 ? "Wiki" : count == 1 ? "Wiki · 1 page" : "Wiki · \(count) pages",
                            systemImage: "book", color: GroupDocLook.Tone.wiki.color)
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func rowList(_ rows: [GroupDocRowItem]) -> some View {
        let all = GroupDocFolder.contents(of: path, in: rows)
        let folders = filter == .lists && path.isEmpty ? [] : all.folders
        let docs = path.isEmpty ? all.docs.filter { filter.holds($0.kind) } : all.docs
        if path.count == 1, chosen == nil, let row = rows.first(where: { $0.preview.folder.starts(with: path) && $0.file != nil }),
           let plan = updates.plans[row.doc.room], !plan.isUpToDate {
            GroupNewerCard(plan: plan) { updates.sheet = .init(doc: row.doc, title: path[0], kind: .update(plan)) }
        }
        if showsWikiRow || !folders.isEmpty || !docs.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                if showsWikiRow {
                    wikiRow
                    if !folders.isEmpty || !docs.isEmpty { RowLine() }
                }
                ForEach(folders) { folder in
                    let inside = rows.filter { $0.preview.folder.starts(with: folder.path) }
                    let look = GroupDocLook.folder(folder)
                    if chosen != nil {
                        choice(look.title, of: inside)
                    } else {
                        Button { path = folder.path } label: {
                            GroupDocCardRow(look.title, subtitle: look.subtitle, systemImage: look.systemImage, color: look.tone.color)
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityElement(children: .combine)
                        .contextMenu { folderMenu(folder, inside) }
                    }
                    if folder.id != folders.last?.id || !docs.isEmpty { RowLine() }
                }
                ForEach(docs) { row in
                    docRow(row)
                    if row.id != docs.last?.id { RowLine() }
                }
            }
            .docsCard()
            .onChange(of: all.folders.isEmpty && all.docs.isEmpty) { _, isEmpty in
                // The last of it was taken away.
                if isEmpty { path = [] }
            }
        }
    }

    private var folderHeader: some View {
        let inside = listedRows.filter { $0.preview.folder.starts(with: path) }
        let folder = GroupDocFolder(path: path, count: inside.count)
        return GroupDocsHeader(folder.name, subtitle: GroupDocLook.files(inside.count),
                               backTitle: "Back to \(path.dropLast().last ?? "all documents")", back: { path.removeLast() }) {
            if canCreate { HeaderButton("Add", systemImage: "plus") { model.addingTo = group.room } }
            HeaderMenu("More for \(folder.name)", systemImage: "ellipsis") { folderMenu(folder, inside, isOpen: true) }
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
            GroupDocCardRow("Couldn’t finish this doc", systemImage: "exclamationmark.triangle", color: theme.danger.color) {
                HeaderPill("Try again", isProminent: true) {
                    Task { await retryIncomplete(row.doc) }
                }
                .disabled(model.isWorking)
            }
        } else if let problem = row.problem {
            GroupDocCardRow(row.title, subtitle: problem, systemImage: "exclamationmark.triangle", color: theme.danger.color) {
                EmptyView()
            }
        } else if chosen != nil {
            choice(GroupDocLook.row(row).title, of: [row])
        } else {
            let look = GroupDocLook.row(row)
            Button {
                Task { await open(row) }
            } label: {
                GroupDocCardRow(look.title, subtitle: look.subtitle, systemImage: look.systemImage, color: look.tone.color)
            }
            .buttonStyle(SoftPress())
            .accessibilityElement(children: .combine)
            .contextMenu {
                Button("Open", systemImage: "doc.text") { Task { await open(row) } }
                docActions(row, fromOpen: false)
            }
        }
    }

    private func showsAccess(_ row: GroupDocRowItem) -> Bool {
        let live = model.group(group.room) ?? group
        return model.canManageAccess(of: row.doc, in: live, accessLevel: row.accessLevel)
            || (model.docNeedsInternet(in: live) && model.lastAccess(row.doc, in: live) != nil)
    }

    /// The one menu a doc has, held down on its row or under More while it's open.
    @ViewBuilder
    private func docActions(_ row: GroupDocRowItem, fromOpen: Bool) -> some View {
        if showsAccess(row) {
            Button("Who can open it", systemImage: "eye") {
                if fromOpen { showingAccess = true } else { access = target(for: [row]) }
            }
        }
        if let link = model.link(to: row.doc, file: row.file, in: group) {
            Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
        }
        updateActions(row, fromOpen: fromOpen)
        if GroupsModel.canRemove(row) {
            if isListed {
                Button("Select several", systemImage: "checkmark") {
                    chosen = [row.id]
                    openedDoc = nil
                }
            }
            Button("Remove from group", systemImage: "trash", role: .destructive) {
                if fromOpen {
                    // Undo is on the list, so this closes first.
                    removeAfterClosing = [row]
                    openedDoc = nil
                } else {
                    remove([row])
                }
            }
        }
    }

    private func place(of row: GroupDocRowItem) -> UUID? { row.file ?? updates.files[row.doc.room] }

    private func present(_ sheet: GroupUpdatesState.Sheet, fromOpen: Bool) {
        if fromOpen {
            updates.next = sheet
            openedDoc = nil
        } else {
            updates.sheet = sheet
        }
    }

    @ViewBuilder
    private func updateActions(_ row: GroupDocRowItem, fromOpen: Bool) -> some View {
        let room = row.doc.room
        if row.doc.docKind == .reader, let place = place(of: row) {
            if updates.remembered.contains(room) {
                if let plan = updates.plans[room], plan.changed.contains(where: { $0.place == place }) {
                    Section("Newer in \(plan.from)") {
                        Button("Update", systemImage: "arrow.triangle.2.circlepath") { Task { await check(row, fromOpen: fromOpen) } }
                    }
                } else {
                    Button("Update from \(updates.fromDrive.contains(room) ? "Google Drive" : "Reader")", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await check(row, fromOpen: fromOpen) }
                    }
                }
            } else if row.accessLevel >= 50, model.readerAttachments != nil {
                Button("Pick the original", systemImage: "link") {
                    present(.init(doc: row.doc, title: row.title, kind: .pick), fromOpen: fromOpen)
                }
            }
            Button("Versions", systemImage: "clock.arrow.circlepath") {
                present(.init(doc: row.doc, title: GroupDocLook.row(row).title, kind: .versions(place)), fromOpen: fromOpen)
            }
        }
    }

    /// Looks again, then shows what would change, or says there's nothing.
    private func check(_ row: GroupDocRowItem, fromOpen: Bool) async {
        guard var plan = await model.originalChanges(row.doc.room, in: group) else {
            updates.notice = "The original couldn’t be reached. Try again."
            return
        }
        // Asked for from one file, so only that one.
        plan = plan.only(place(of: row))
        if plan.isUpToDate {
            updates.notice = "Up to date"
        } else {
            present(.init(doc: row.doc, title: GroupDocLook.row(row).title, kind: .update(plan)), fromOpen: fromOpen)
        }
    }

    /// What's newer in the original of the file that's open, for the person who added it and nobody else.
    private func newerFile(_ opened: OpenedGroupDoc) -> (row: GroupDocRowItem, plan: GroupRefresh)? {
        guard let row = listedRows.first(where: { $0.id == opened.id }), row.accessLevel >= 50,
              let plan = updates.plans[opened.doc.room]?.only(place(of: row)), !plan.changed.isEmpty else { return nil }
        return (row, plan)
    }

    /// A single file is looked at when its page opens. A folder's files were looked at with the folder.
    private func lookQuietly(_ opened: OpenedGroupDoc) async {
        guard opened.doc.docKind == .reader, opened.file == nil, updates.remembered.contains(opened.doc.room),
              opened.accessLevel >= 50 else { return }
        updates.plans[opened.doc.room] = await model.originalChanges(opened.doc.room, in: group)
    }

    /// Which docs have an original kept, and what's newer in the folder that's open.
    private func lookAtOriginals() async {
        #if DEBUG
        if model.debugDocs { return }
        #endif
        guard let origins = model.origins else { return }
        var seen = Set<String>()
        for row in listedRows where row.doc.docKind == .reader && seen.insert(row.doc.room).inserted {
            if row.file == nil, updates.files[row.doc.room] == nil, let now = await model.currentFile(nil, in: row.doc, group: group) {
                updates.files[row.doc.room] = now.place
            }
            if let origin = await origins.groupOrigin(row.doc.room), !origin.files.isEmpty {
                updates.remembered.insert(row.doc.room)
                if origin.files.values.contains(where: \.isDrive) { updates.fromDrive.insert(row.doc.room) }
            }
        }
        if path.count == 1, let row = listedRows.first(where: { $0.preview.folder.starts(with: path) && $0.file != nil }),
           updates.remembered.contains(row.doc.room), row.accessLevel >= 50 {
            updates.plans[row.doc.room] = await model.originalChanges(row.doc.room, in: group)
        }
    }

    @ViewBuilder
    private func updateSheet(_ sheet: GroupUpdatesState.Sheet) -> some View {
        switch sheet.kind {
        case .update(let plan):
            GroupUpdateSheet(title: sheet.title, plan: plan, start: { leaving, removingGone in
                await model.startUpdate(plan, titled: sheet.title, leaving: leaving, removingGone: removingGone, in: group)
            }, onClose: {
                updates.plans[plan.room] = nil
                updates.sheet = nil
            })
        case .versions(let place):
            versionsPage(sheet, place: place)
        case .pick:
            if let source = model.readerAttachments {
                ReaderFileSheet("Pick the original", action: "Pick", source: source, onPickFolder: { folder in
                    await model.pickOriginalFolder(folder, for: sheet.doc, group: group)
                    return nil
                }) { item in
                    Task {
                        await model.pickOriginal(item, for: sheet.doc, place: updates.files[sheet.doc.room], group: group)
                        await lookAtOriginals()
                    }
                }
            }
        }
    }

    private func versionsPage(_ sheet: GroupUpdatesState.Sheet, place: UUID) -> some View {
        let canRestore = listedRows.first { $0.doc.room == sheet.doc.room }.map { $0.accessLevel >= 50 } ?? false
        return GroupVersionsView(title: sheet.title, load: {
            #if DEBUG
            if model.debugDocs { return GroupUpdateSample.versions }
            #endif
            let versions = await model.fileVersions(place, in: sheet.doc, group: group)
            let replay = try? await model.readDoc(sheet.doc, in: group).replay
            let inFolder = listedRows.contains { $0.doc.room == sheet.doc.room && $0.file != nil }
            let comments = (replay?.comments ?? []).filter { !inFolder || $0.targetID == place }.map(\.date)
            let from = await model.origins?.groupOrigin(sheet.doc.room)?.files[place]
            return GroupVersionRow.rows(versions, comments: comments, own: model.ownUsername, fromOwn: from?.sent ?? [],
                                        from: from?.isDrive == true ? "Google Drive" : "your Reader", now: Date())
        }, restore: canRestore ? { version in
            guard let current = await model.currentFile(place, in: sheet.doc, group: group) else { return "It’s no longer in the doc." }
            let result = await model.restore(version, at: place, in: sheet.doc, expected: current.attachment.id, group: group)
            if case .replaced = result { return nil }
            return "Couldn’t restore: \(GroupsModel.words(result))."
        } : nil, onClose: { updates.sheet = nil })
    }

    /// Whose access these rows share: one doc, or the files of one folder. Nil when it's more than that.
    private func target(for rows: [GroupDocRowItem]) -> AccessTarget? {
        guard let row = rows.first, rows.allSatisfy({ $0.doc.room == row.doc.room }),
              showsAccess(row) else { return nil }
        return AccessTarget(doc: row.doc, isFolder: row.file != nil, folderName: row.preview.folder.last)
    }

    /// A doc that can't be read has no name here; its link sheet says where the request stands.
    private func ownRequestRow(_ request: GroupDocOwnRequest) -> some View {
        Button {
            model.linkedDoc = GroupDocLink(group: group.room, doc: request.room)
        } label: {
            GroupDocCardRow("Restricted doc", subtitle: request.declined.map {
                "@\($0.by) declined, \(GroupDocDay.text($0.date))"
            } ?? request.asked.map { "Asked \(GroupDocDay.text($0))" } ?? "Request sent",
                            systemImage: "lock", color: GroupDocLook.Tone.locked.color)
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Removing

    @ViewBuilder
    private func folderMenu(_ folder: GroupDocFolder, _ inside: [GroupDocRowItem], isOpen: Bool = false) -> some View {
        if !isOpen { Button("Open", systemImage: "folder") { path = folder.path } }
        // A folder that is one doc has a link and access of its own.
        if folder.path.count == 1, let row = inside.first, row.file != nil, inside.allSatisfy({ $0.doc.room == row.doc.room }) {
            if showsAccess(row) {
                Button("Who can open it", systemImage: "eye") { access = AccessTarget(doc: row.doc, isFolder: true) }
            }
            if let link = model.link(to: row.doc, in: group) {
                Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
            }
        }
        if !inside.isEmpty, inside.allSatisfy(GroupsModel.canRemove) {
            if isListed { Button("Select several", systemImage: "checkmark") { chosen = Set(inside.map(\.id)) } }
            Button("Remove from group", systemImage: "trash", role: .destructive) { ask(inside, folder: folder.name) }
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
        let all = Set(rows.map(\.id))
        // What's ticked on this page: a folder is one, however many files it holds.
        let ticked = shown.folders.filter { folder in
            let ids = listedRows.filter { $0.preview.folder.starts(with: folder.path) }.map(\.id)
            return !ids.isEmpty && ids.allSatisfy { chosen?.contains($0) == true }
        }.count + shown.docs.filter { chosen?.contains($0.id) == true }.count
        return GroupDocsHeader("\(ticked) selected", backTitle: "Cancel", back: { chosen = nil }) {
            HeaderButton("Select all", systemImage: "checkmark") { chosen = chosen == all ? [] : all }
        }
    }

    /// All of them are here to choose from.
    private var isListed: Bool { if case .ready = listState { true } else { false } }

    private var listedRows: [GroupDocRowItem] {
        if case .ready(let rows) = listState { model.shownRows(rows, in: group) } else { [] }
    }

    /// A row while choosing. A folder stands for everything in it.
    private func choice(_ title: String, of rows: [GroupDocRowItem]) -> some View {
        let ids = Set(rows.map(\.id)), isOn = !ids.isEmpty && ids.isSubset(of: chosen ?? []), isAllowed = rows.allSatisfy(GroupsModel.canRemove)
        return Button {
            if isOn { chosen?.subtract(ids) } else { chosen?.formUnion(ids) }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .foregroundStyle(isOn ? Theme.current.accent.color : Theme.current.textSecondary.color)
                    .fixedIcon()
                    .accessibilityHidden(true)
                Text(title)
                    .font(Typeface.headline)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Space.s4)
            .contentShape(Rectangle())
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
            HStack(spacing: Space.s2) {
                HeaderPill("Access", expands: true, primaryText: true) { access = target(for: rows) }
                    .disabled(target(for: rows) == nil)
                    .background(.regularMaterial, in: Capsule())
                HeaderPill("Remove", expands: true, isDestructive: true) {
                    if rows.count == 1 {
                        self.chosen = nil
                        remove(rows)
                    } else {
                        ask(rows)
                    }
                }
                .background(.regularMaterial, in: Capsule())
            }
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
        #if DEBUG
        if model.debugDocs { return }
        #endif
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

    /// The open doc, for the presentation its kind uses.
    private func openedBinding(isDatabase: Bool) -> Binding<OpenedGroupDoc?> {
        Binding { openedDoc.flatMap { ($0.doc.docKind == .database) == isDatabase ? $0 : nil } } set: { openedDoc = $0 }
    }

    private func openedClosed() {
        showingAccess = false
        removedBy = nil
        remove(removeAfterClosing)
        removeAfterClosing = []
        updates.sheet = updates.next
        updates.next = nil
        Task {
            await model.loadDocs(in: group)
            requests = await model.reviewableRequests(in: group)
            ownRequests = await model.ownDocRequests(in: group)
        }
    }

    /// What the open doc is. Its own name is at the top of the page itself.
    private static func kindName(_ kind: GroupDocKind?) -> String {
        switch kind {
        case .list?: "List"
        case .database?: "Database"
        default: "Doc"
        }
    }

    private func host(_ doc: GroupDoc) -> (any GroupDocHosting)? { doc.docKind.flatMap { model.docHosts[$0] } }

    private func isFolder(_ opened: OpenedGroupDoc) -> Bool {
        host(opened.doc)?.files(room: opened.doc.room, replay: opened.replay) != nil
    }

    @ViewBuilder
    private func openedMenu(_ opened: OpenedGroupDoc) -> some View {
        if sampleState != nil {
            Button("Who can open it", systemImage: "eye") { showingAccess = true }
        } else if let row = listedRows.first(where: { $0.id == opened.id }) {
            docActions(row, fromOpen: true)
        } else {
            if let link = model.link(to: opened.doc, file: opened.file, in: group) {
                Menu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: link) }
            }
            if model.canManageAccess(of: opened.doc, in: model.group(group.room) ?? group, accessLevel: opened.accessLevel) {
                Button("Who can open it", systemImage: "eye") { showingAccess = true }
            }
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
                } else if fills || opened.doc.docKind == .reader || opened.doc.docKind == .database {
                    // These have their own header, with these in its More.
                    page(opened).environment(\.groupDocMenu, AnyView(openedMenu(opened)))
                } else {
                    page(opened).sheetHeader(Self.kindName(opened.doc.docKind), close: "Done", onClose: { openedDoc = nil }) {
                        HeaderButton("Comments", systemImage: "bubble.left") { showingDocComments = true }
                        HeaderMenu("More", systemImage: "ellipsis") { openedMenu(opened) }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                if removedBy == nil, let newer = newerFile(opened) {
                    GroupNewerCard(plan: newer.plan) { Task { await check(newer.row, fromOpen: true) } }
                        .padding(.horizontal, Space.s4)
                }
            }
            .task(id: opened.id) { await lookQuietly(opened) }
            .safeAreaInset(edge: .bottom) {
                // A database keeps "Who can open it" in More, clear of its comment field.
                if (fills || opened.doc.docKind != .reader), opened.doc.docKind != .database, removedBy == nil, model.canManageAccess(of: opened.doc, in: model.group(group.room) ?? group, accessLevel: opened.accessLevel) {
                    GroupDocAccessLine(model: model, group: model.group(group.room) ?? group, doc: opened.doc,
                                       isShowingAccess: showingAccess, open: { showingAccess = true })
                }
            }
            .onAppear { model.editingDocs.insert(opened.doc.room) }
            .onDisappear { model.editingDocs.remove(opened.doc.room) }
            .sheet(isPresented: $showingDocComments) {
                NavigationStack {
                    SwiftUI.Group {
                        GroupDocCommentsSection(comments: opened.replay.comments, canComment: opened.accessLevel >= 25,
                                                isBusy: postsUnderway > 0, titled: false) { value in
                            do {
                                try await comment(GroupDocCommentPost(text: value).encoded(), in: opened)
                                return true
                            } catch { return false }
                        }.padding(Space.s4)
                    }.sheetHeader("Comments", onClose: { showingDocComments = false })
                }.halfSheet()
            }
            .environment(\.docSampleState, sampleState)
            #if DEBUG
            .environment(\.docSamplePage, opened.doc.docKind == .database ? model.debugDatabasePage : nil)
            #endif
            .environment(\.docUsername, model.ownUsername)
            .environment(\.docCommentLevel, opened.accessLevel)
            .environment(\.changeDocComment, { payload in try await comment(payload, in: opened) })
            .environment(\.freshDocLevel, { await model.freshDocLevel(opened.doc, group: model.group(group.room) ?? group) })
            .task(id: model.docChanges[opened.doc.room]) { await refreshOpened(opened.doc.room) }
            .navigationDestination(isPresented: $showingAccess) {
                DocumentAccessView(model: model, group: model.group(group.room) ?? group, doc: opened.doc, isFolder: isFolder(opened),
                                   folderName: opened.file.flatMap { _ in listedRows.first { $0.id == opened.id }?.preview.folder.last })
            }
        }
    }

    private func comment(_ payload: String, in opened: OpenedGroupDoc) async throws {
        #if DEBUG
        if model.debugDocs { return try samplePost(payload, opened: opened) }
        #endif
        try await sending { try await model.postDocCommentPayload(payload, in: opened.doc, group: group) }
        model.posted(in: opened.doc.room)
    }

    private func accessLine(_ opened: OpenedGroupDoc) -> AnyView? {
        let live = model.group(group.room) ?? group
        guard model.canManageAccess(of: opened.doc, in: live, accessLevel: opened.accessLevel) else { return nil }
        return AnyView(GroupDocAccessLine(model: model, group: live, doc: opened.doc, isShowingAccess: showingAccess,
                                         open: { showingAccess = true }, inline: true))
    }

    private var sampleState: String? {
        #if DEBUG
        if model.debugDocs { return model.debugDocState }
        #endif
        return nil
    }

    private var draftStore: SavedSnapshotStore? {
        #if DEBUG
        if model.debugDocs { return nil }
        #endif
        return model.snapshotStore
    }

    @ViewBuilder
    private func page(_ opened: OpenedGroupDoc) -> some View {
        if let host = host(opened.doc) {
            let postMutation: GroupDocEventPoster = { payload in
                #if DEBUG
                if model.debugDocs { return try samplePost(payload, opened: opened) }
                #endif
                try await sending { try await model.postDocMutation(payload, in: opened.doc, group: group) }
                model.posted(in: opened.doc.room)
            }
            let postComment: GroupDocCommentPoster = { payload in
                try await comment(payload, in: opened)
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
            .environment(\.groupAccessLine, accessLine(opened))
            .environment(\.groupDraftStore, draftStore)
            .environment(\.groupDraftRoom, group.room)
            .environment(\.docGroupName, group.name)
            .environment(\.docUsername, model.ownUsername)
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

    #if DEBUG
    private func openSample(_ row: GroupDocRowItem) {
        let sample = row.doc.docKind == .list ? model.debugListHistory
            : row.title == "Route notes" ? model.debugDocHistory
            : row.title == "Garden plan" ? model.debugDatabaseHistory : nil
        guard let history = sample else { return }
        openedDoc = OpenedGroupDoc(doc: row.doc, replay: .replay(history, owner: "mckay"), accessLevel: GroupsModel.sampleDocLevel(history))
    }

    private func samplePost(_ payload: String, opened: OpenedGroupDoc) throws {
        guard var history = (opened.doc.docKind == .list ? model.debugListHistory : model.debugDocHistory), model.debugDocState != "offline" else { throw URLError(.notConnectedToInternet) }
        history = SharedRoomHistory(events: history.events + [.post(id: UUID().uuidString, sender: "mckay", date: .now, body: payload)],
                                    members: history.members, isEncrypted: true)
        if opened.doc.docKind == .list { model.debugListHistory = history } else { model.debugDocHistory = history }
        openedDoc = OpenedGroupDoc(doc: opened.doc, replay: .replay(history, owner: "mckay"), accessLevel: GroupsModel.sampleDocLevel(history))
    }

    private static let databasePages: Set<String> = [
        "db", "db-board", "db-gal", "db-cal", "db-time", "m-col", "m-status", "db-type", "m-views", "db-save",
        "db-filter", "m-db", "db-row", "forms", "form", "rules", "db-export",
    ]

    /// Opens the page a screenshot asked for, once the made-up list is up.
    private func showDebugPage() {
        guard let page = model.debugDocsPage else { return }
        model.debugDocsPage = nil
        if Self.databasePages.contains(page), let row = listedRows.first(where: { $0.title == "Garden plan" }) {
            model.debugDatabasePage = page
            openSample(row)
        }
        switch page {
        case "gfile", "comments", "m-comment":
            if let row = listedRows.first(where: { $0.title == "Route notes" }) { openSample(row) }
        case "gfolder", "m-gdoc":
            path = ["Uintas trip"]
            if page == "gfolder", let row = listedRows.first(where: { $0.folderName != nil }) { updates.plans[row.doc.room] = GroupUpdateSample.folder }
        case "gupdate", "gversions":
            if let row = listedRows.first(where: { $0.folderName != nil }) {
                updates.sheet = page == "gupdate"
                    ? .init(doc: row.doc, title: "Uintas trip", kind: .update(GroupUpdateSample.gone))
                    : .init(doc: row.doc, title: "Backcountry permit", kind: .versions(row.file ?? UUID()))
            }
        case "gselect": chosen = Set(listedRows.filter { $0.title != "Garden plan" && $0.title != "Packing" }.map(\.id))
        case "access", "m-level": access = listedRows.first { $0.folderName != nil }.flatMap { target(for: [$0]) }
        case "wiki", "m-wiki": wikiPage = WikiPagePlace.front(of: wikiChannels, in: group, model: model)
        case "gadd": model.addingTo = group.room
        case "gaddas": chosenWriting = GroupUpdateSample.writing
        case "pick-read": pickingFromReader = true
        default: break
        }
    }
    #endif

    private func open(_ row: GroupDocRowItem) async {
        #if DEBUG
        if model.debugDocs { openSample(row); return }
        #endif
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
            showingAccess = model.openingDocAccess == room
            model.openingDocAccess = nil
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
            if folder.isRunning || folder.isPaused {
                HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                    Text(folder.name)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer(minLength: 0)
                    Text("\(folder.done) of \(folder.total)")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                        .accessibilityLabel(added)
                }
                ProgressView(value: folder.progress)
                    .tint(theme.accent.color)
                if folder.isWaiting, !folder.isPaused {
                    Text("Waiting for a connection")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                SideBySide {
                    if folder.isRunning {
                        HeaderPill(folder.isPaused ? "Pausing…" : "Pause", expands: true, primaryText: true) { model.pauseFolder(in: group) }
                            .disabled(folder.isPaused)
                    } else {
                        HeaderPill("Resume", isProminent: true, expands: true) { model.retryFolder(in: group) }
                    }
                    HeaderPill("Cancel", expands: true, primaryText: true) { model.stopFolder(in: group) }
                }
            } else {
                Text("\(folder.name): \(added)")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text(folder.problem ?? "Couldn’t \(folder.isUpdate ? "update" : "read") \(folder.unread.formatted())")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.s2) {
                    if folder.problem != nil || !folder.unreadFiles.isEmpty {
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
        case .uploading(let id, let filename, let progress):
            let waiting = model.waitingFiles.contains(id)
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(spacing: Space.s3) {
                    Text(waiting ? "Waiting for a connection" : "Uploading \(filename)")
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
                    .disabled(model.docUploadTasks[group.room] == nil || (progress >= 1 && !waiting))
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

/// Who can open the doc that's open, in one line that opens the whole list. Only its managers see it.
struct GroupDocAccessLine: View {
    let model: GroupsModel
    let group: Group
    let doc: GroupDoc
    let isShowingAccess: Bool
    let open: () -> Void
    var inline = false
    @State private var line: String?

    private var displayedLine: String? {
        #if DEBUG
        if model.debugDocs {
            let access = GroupsModel.sampleDocAccess(doc, in: group)
            return Self.words(members: access.access(for: .member), guests: access.access(for: .guest))
        }
        #endif
        return line
    }

    static func words(members: GroupDocAccess, guests: GroupDocAccess) -> String {
        func can(_ access: GroupDocAccess) -> String {
            switch access {
            case .edit: "can edit"
            case .comment: "can comment"
            case .view: "can view"
            case .noAccess: "can’t open it"
            }
        }
        return "Members \(can(members)), guests \(can(guests))"
    }

    var body: some View {
        SwiftUI.Group {
            if let line = displayedLine {
                if inline {
                    Button(action: open) { Label(line, systemImage: "eye").font(Typeface.caption) }
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .accessibilityHint("Who can open it")
                } else {
                HeaderPill(line, systemImage: "eye", expands: true, action: open)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .accessibilityHint("Who can open it")
                }
            }
        }
        // Read again after the sheet that changes it closes.
        .task(id: isShowingAccess) {
            guard !isShowingAccess else { return }
            do {
                let snapshot = try await model.docAccessSnapshot(doc, in: group)
                guard !Task.isCancelled else { return }
                model.rememberAccess(snapshot, in: group)
                line = Self.words(members: snapshot.access(for: .member), guests: snapshot.access(for: .guest))
            } catch {
                guard !Task.isCancelled else { return }
                if error as? SharedRoomError == .notAllowed { model.forgetAccess(doc, in: group) }
                line = nil
            }
        }
    }
}
