import SwiftUI
import TotalityCore
import TotalityUI

/// The Reader's front page, or one folder of the library. The front page lists everything together by the
/// chosen order under the journal; a folder lists its folders first, then everything else.
struct ReaderFolderView: View {
    let folder: UUID?
    let model: ReaderModel
    @Binding var path: [ReaderRoute]
    @Environment(\.isOffline) private var isOffline
    @AppStorage("reader.sort") private var sort = ReaderSort.opened

    @State private var importing = false
    @State private var namingFolder = false
    @State private var renaming: ReaderItem?
    @State private var name = ""
    @State private var moving: ReaderItem?
    /// A doc being shared (issue 228).
    @State private var sharing: ReaderItem?
    @State private var deleting: ReaderItem?
    @State private var linkingDrive = false
    #if DEBUG
    @State private var sampleDrive = false
    @State private var sampleDriveDoc = false
    #endif
    @State private var adding = false
    @State private var pendingAdd: (() -> Void)?
    @State private var showingTypography = false
    @State private var importBatch: UUID?
    @State private var importStep: LibraryImportStep?
    @State private var importOutcomes: [LibraryImportOutcome] = []
    @State private var showsImportDetails = false
    @State private var filter = ReaderFilter.all
    @State private var chatShare: ShareRequest?
    @State private var groupFile: ReaderAttachment?
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @Environment(\.groupFilePresenter) private var groupFilePresenter
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var movingSelection = false
    @State private var deletingSelection = false
    @State private var showingOffline = false
    @State private var remindDraft: RemindMeDraft?

    private struct ListTop {
        let offline: Bool
        let failed: Bool
        let unreadable: Int
        let driveProblem: String?
    }

    @State private var atTop = true
    @State private var heldCovers: [ShelfEntry]?
    @State private var heldTop: ListTop?
    private var listTop: ListTop {
        heldTop ?? ListTop(offline: isOffline, failed: model.libraryRefreshFailed, unreadable: model.unreadable,
                           driveProblem: model.drive?.problem)
    }

    private static let addButtonClearance = Metric.addButton + Space.s5

    private var theme: Theme { .current }
    private var current: ReaderItem? { folder.flatMap { id in model.library.folders.first { $0.id == id } } }
    private var isTop: Bool { folder == nil }
    private var title: String { isTop ? "Reader" : current?.displayTitle ?? "Folder" }
    var body: some View {
        // The header sits above the list rather than over it, so the list stops at its edge and the page's
        // one backdrop runs behind both without a seam (2026-12-02).
        VStack(spacing: 0) {
            header
            content
                .reportsAtTop($atTop)
                .onChange(of: atTop) { _, top in
                    heldTop = top ? nil : listTop
                    heldCovers = top || !isTop ? nil : model.coverShelf
                }
                // On each folder's list, not on a document being read.
                .pullsToRefresh(with: model.refresher)
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: Space.s2) {
                        if listTop.offline {
                            OfflineLine()
                                .padding(.horizontal, Space.s4)
                        }
                        RefreshStatusLine(model.refresher)
                        if listTop.failed {
                            FailedRefreshCard(
                                hasSaved: !model.library.items.isEmpty || !model.library.folders.isEmpty,
                                "Couldn’t refresh the library"
                            ) { Task { await model.load() } }
                            .padding(.horizontal, Space.s4)
                        }
                    }
                    .padding(.vertical, (listTop.offline || listTop.failed) ? Space.s2 : 0)
                }
        }
            .safeAreaInset(edge: .bottom, spacing: 0) { if selecting { selectionBar } }
            .background(Backdrop())
            .overlay(alignment: .bottom) { undoDelete }
            .background { searchShortcut }
            .onChange(of: filter) { selected = [] }
            .navigationTitle(title)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .onHomeShortcut(.addReading, ready: isTop && model.phase == .ready) { adding = true }
            .sheet(isPresented: $adding, onDismiss: {
                let action = pendingAdd
                pendingAdd = nil
                action?()
            }) { addSheet }
            .picksFiles(isPresented: $importing, multiple: true) { startImport($0) }
            .alert("New folder", isPresented: $namingFolder) {
                TextField("Name", text: $name)
                // Not disabled while empty: a button that opens disabled keeps doing nothing once it's enabled.
                Button("Create") {
                    let title = cleanedName
                    guard !title.isEmpty else { return }
                    Task { await model.newFolder(title, in: folder) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename", isPresented: isRenaming, presenting: renaming) { entry in
                TextField("Name", text: $name)
                Button("Save") {
                    let title = cleanedName
                    guard !title.isEmpty else { return }
                    Task { await model.rename(entry, to: title) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(deleteTitle, isPresented: isDeleting, titleVisibility: .visible, presenting: deleting) { entry in
                Button("Delete", role: .destructive) {
                    Task { await model.delete(entry) }
                }
            } message: { _ in
                Text("Everything inside stays in Recently deleted for 30 days.")
            }
            .sheet(isPresented: $showingTypography) { ReadingTypographySheet() }
            .sheet(isPresented: $showingOffline) { ReaderOfflineSheet(model: model) }
            .sheet(item: $remindDraft) { draft in RemindMeSheet(draft: draft) { remindDraft = nil } }
            .addToTasksSheet(taskDraft, maker: model.taskMaker) { made in model.notice = made.line }
            .sheet(isPresented: $movingSelection) {
                ReaderMoveSheet(entries: selectedItems, library: model.library) { destination in
                    let items = selectedItems
                    endSelecting()
                    Task { for item in items { await model.move(item, to: destination) } }
                }
            }
            .confirmationDialog("Delete the selected folders and everything inside?", isPresented: $deletingSelection, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteSelection() }
            } message: {
                Text("Everything inside stays in Recently deleted for 30 days.")
            }
            #if DEBUG
            .onAppear { applyDebugRoute() }
            .onChange(of: model.debugRoute) { applyDebugRoute() }
            #endif
            .chatShareSheet(item: $chatShare)
            .sheet(item: $groupFile) { file in groupFilePresenter?(file) }
            .sheet(item: $sharing) { entry in
                if let shared = model.shared {
                    ShareDocSheet(model: model, shared: shared, target: .item(entry)) { room in
                        sharing = nil
                        if let room { path.append(.sharedDoc(room)) }
                    }
                }
            }
            #if DEBUG
            .sheet(isPresented: $sampleDriveDoc) {
                let entry = DriveEntry(id: "budget", name: "Budget 2027", mime: "text/markdown")
                let file = DriveOpenedFile(entry: entry, account: "", folderID: entry.id,
                                           data: Data("# Budget 2027\n\nGear, 1,200. Permits, 90. Cabin, 42 a head.".utf8),
                                           mime: entry.mime, version: nil, modifiedAt: nil)
                DriveTextEditor(file: file, drive: nil) { _ in }
            }
            .sheet(isPresented: $sampleDrive) { DriveLinkSample() }
            #endif
            .sheet(isPresented: $linkingDrive) {
                if let drive = model.drive { DriveLinkSheet(model: drive) }
            }
            .task {
                // Linked folders sit with the library's own.
                guard folder == nil else { return }
                await model.drive?.load()
                // The Shared pill counts what's waiting.
                await model.shared?.refresh()
            }
            .sheet(item: $moving) { entry in
                ReaderMoveSheet(entries: [entry], library: model.library) { destination in
                    Task { await model.move(entry, to: destination) }
                }
            }
    }

    /// Only the screen on top presents the sheet, so a document pushed over this list shows its own.
    private var taskDraft: Binding<TaskDraft?> {
        Binding(get: { path.last?.opens == folder ? model.taskDraft : nil }, set: { model.taskDraft = $0 })
    }

    private var selectedItems: [ReaderItem] {
        (model.library.folders + model.library.items).filter { selected.contains($0.id) && $0.kind != .journal }
    }

    private func endSelecting() {
        selecting = false
        selected = []
    }

    private func requestDeleteSelection() {
        if selectedItems.contains(where: { $0.kind == .folder && !model.library.descendants(of: $0.id).isEmpty }) {
            deletingSelection = true
        } else {
            deleteSelection()
        }
    }

    private func deleteSelection() {
        let items = selectedItems
        endSelecting()
        Task { await model.delete(items) }
    }

    private var selectionBar: some View {
        HStack(spacing: Space.s3) {
            HeaderPill("Cancel", expands: true) { endSelecting() }
            HeaderPill("Move", expands: true) { movingSelection = true }.disabled(selected.isEmpty)
            HeaderPill("Delete", expands: true, isDestructive: true) { requestDeleteSelection() }.disabled(selected.isEmpty)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    private func selectionRow(_ item: ReaderItem) -> some View {
        let isSelected = selected.contains(item.id)
        return Button {
            if isSelected { selected.remove(item.id) } else { selected.insert(item.id) }
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .foregroundStyle(isSelected ? theme.accent.color : theme.textSecondary.color)
                    .accessibilityHidden(true)
                ReaderRow(item: item, snippet: detail(for: item), model: model)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var undoDelete: some View {
        if let item = model.recentlyDeleted {
            let count = model.deletedBatch(with: item).count
            UndoBar(count > 1 ? "Deleted \(count) items" : "Deleted “\(item.displayTitle)”", onUndo: {
                Task { await model.undoDelete(item) }
            }, onDismiss: { model.recentlyDeleted = nil })
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)
                .task(id: item.id) {
                    try? await Task.sleep(for: .seconds(8))
                    if !Task.isCancelled, model.recentlyDeleted?.id == item.id { model.recentlyDeleted = nil }
                }
        }
    }

    private func retryImport(_ outcome: LibraryImportOutcome) {
        guard importBatch == nil else { return }
        let batch = UUID()
        importBatch = batch
        Task {
            await model.importLibraryFiles([outcome.url], into: folder) { _ in } completed: { replaceOutcome(with: $0) }
            importBatch = nil
        }
    }

    private func replaceOutcome(with again: LibraryImportOutcome) {
        if let index = importOutcomes.firstIndex(where: { $0.url == again.url }) {
            importOutcomes[index] = LibraryImportOutcome(id: importOutcomes[index].id, url: again.url, name: again.name, failure: again.failure)
        }
    }

    private func startImport(_ urls: [URL]) {
        guard importBatch == nil, !urls.isEmpty else { return }
        let batch = UUID()
        importBatch = batch
        importOutcomes = []
        showsImportDetails = urls.count > 1
        Task {
            await model.importLibraryFiles(urls, into: folder) { step in
                guard importBatch == batch, step.index == importOutcomes.count else { return }
                if let previous = importStep, previous.index == step.index,
                   step.file.fraction < 1, step.file.fraction - previous.file.fraction < 0.01 {
                    return
                }
                importStep = step
            } retried: { again in
                replaceOutcome(with: again)
            } completed: { outcome in
                importOutcomes.append(outcome)
            }
            importStep = nil
            importBatch = nil
        }
    }

    @ViewBuilder private var importFeedback: some View {
        if importBatch != nil || !importOutcomes.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                if importBatch != nil, let step = importStep, step.index == importOutcomes.count {
                    Text("Importing file \(step.index + 1) of \(step.total)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    ImportBar(progress: step.file)
                }
                if !importOutcomes.isEmpty {
                    HStack(spacing: Space.s2) {
                        let failed = importOutcomes.filter { $0.failure != nil }.count
                        HeaderPill("\(importOutcomes.count - failed) added · \(failed) failed", systemImage: "list.bullet") {
                            showsImportDetails = true
                        }
                        Spacer(minLength: 0)
                        if importBatch == nil {
                            Button("Dismiss", systemImage: "xmark") { importOutcomes = [] }
                                .labelStyle(.iconOnly)
                                .buttonStyle(TextPress())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Space.s2)
            .background(Backdrop())
        }
    }

    private var importDetails: some View {
        ImportPage(
            outcomes: importOutcomes, step: importStep, isRunning: importBatch != nil,
            retry: retryImport, onBack: { showsImportDetails = false }
        )
    }

    private var cleanedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        let count = insideCount(deleting)
        let inside = count == 1 ? "1 item" : "\(count) items"
        return "Delete \(deleting.displayTitle) and the \(inside) inside?"
    }

    private func insideCount(_ entry: ReaderItem) -> Int {
        model.library.descendants(of: entry.id).filter { $0.kind != .folder }.count
    }

    private var addSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                ModuleHeader("Add", backTitle: "Close", onBack: { adding = false }) { EmptyView() }
                .padding(.bottom, Space.s1)
                GlassGroup {
                    VStack(spacing: 0) {
                        addAction("Doc", "doc.text", 5) { createDoc() }
                        if isTop {
                            RowLine()
                            addAction("Article", "newspaper", 2) { Task { _ = await model.openNewArticle() } }
                        }
                        RowLine()
                        addAction("Folder", "folder", 4) { name = ""; namingFolder = true }
                    }
                }
                GlassGroup {
                    VStack(spacing: 0) {
                        addAction("From files", "square.and.arrow.down", 0) { importing = true }.disabled(importBatch != nil)
                        if model.drive?.isAvailable == true {
                            RowLine()
                            addAction("From Google Drive", "folder", 5) { linkingDrive = true }
                        }
                    }
                }
            }
            .headerPageInsets()
        }
        .background(Backdrop())
        .halfSheet()
    }

    private func addAction(_ title: String, _ symbol: String, _ tone: Int, action: @escaping () -> Void) -> some View {
        Button {
            adding = false
            pendingAdd = action
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: symbol)
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.light.accentOn.color)
                    .fixedIcon()
                    .frame(width: Space.s7, height: Space.s7)
                    .background(CoverTone.all[tone].color, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                Chevron()
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    /// The More menu of the m-lib mockup.
    @ViewBuilder private var moreMenu: some View {
        if !isTop {
            Button("Search this folder", systemImage: "magnifyingglass") { find() }
            // The way back up, past the folder above.
            Section("Go to") {
                Button("Reader", systemImage: "books.vertical") { path = [] }
                let crumbs = model.library.path(to: folder)
                ForEach(Array(crumbs.dropLast().enumerated()), id: \.element.id) { index, crumb in
                    Button(crumb.displayTitle, systemImage: "folder") {
                        path = crumbs.prefix(index + 1).map { .folder($0.id) }
                    }
                }
            }
        }
        Button("Select", systemImage: "checkmark") {
            selected = []
            selecting = true
        }
        Section("Sort by") {
            Picker("Sort by", selection: $sort) {
                ForEach(ReaderSort.allCases, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section("More") {
            if model.drive?.isAvailable == true {
                Button("Google Drive", systemImage: "folder") { linkingDrive = true }
            }
            Button("Offline", systemImage: "arrow.down.circle") { showingOffline = true }
            Button(model.trash.isEmpty ? "Recently Deleted" : "Recently Deleted (\(model.trash.count))", systemImage: "trash") {
                path.append(.trash)
            }
            Button("Text settings", systemImage: "textformat.size") { showingTypography = true }
            AskTotalityMenuButton(context: AIAskContext(module: .reader))
        }
    }

    private func find() {
        model.query = ""
        path.append(.find(folder))
    }

    /// Command-P searches whatever is in front, whether or not its button is on screen.
    private var searchShortcut: some View {
        Button("Search", action: find)
            .keyboardShortcut("p", modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var headerActions: some View {
        HeaderButton("Add to the Reader", systemImage: "plus") { adding = true }
        HeaderMenu("More", systemImage: "ellipsis") { moreMenu }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if isTop {
                HStack(spacing: Space.s2) {
                    ScreenTitle(title)
                    headerActions
                }
            } else {
                PageBar(onBack: { if !path.isEmpty { path.removeLast() } }) {
                    PageBarTitle(title, detail: current.map { model.fileCount(in: $0) })
                } trailing: {
                    headerActions
                }
            }
            importFeedback
                .sheet(isPresented: $showsImportDetails) { importDetails }
            if importBatch == nil, let importing = model.importing { ImportBar(progress: importing) }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s2)
    }

    private func createDoc() {
        Task {
            if let item = await model.newNote(in: folder) { path.append(.item(item)) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            PageShape(.list)
                .statePage()
        case .failed:
            ProblemCard(
                "Your Reader didn't open", systemImage: "exclamationmark.triangle",
                detail: "This device's storage couldn't be read. Close the Reader and try again."
            )
            .statePage()
        case .ready where folder != nil && current == nil:
            ReaderMessage(
                systemImage: "folder.badge.questionmark",
                title: "This folder is gone",
                detail: "It was deleted or moved. Anything that was inside is at the top of your Reader, or in Recently deleted."
            )
        case .ready where isTop && filter == .shared && model.shared != nil:
            if let shared = model.shared { SharedDocsList(shared: shared) { frontTop } }
        case .ready where isTop:
            frontList
        case .ready:
            folderList
        }
    }

    private var journalLink: some View {
        NavigationLink(value: ReaderRoute.journal(nil)) {
            JournalRow(model: model)
        }
        .accessibilityIdentifier("reader.journalRow")
        .contextMenu {
            JournalActions { action in
                model.journalAction = action
                path.append(.journal(nil))
            }
        }
    }

    /// Search, the covers and the pills, which scroll away with the list under them.
    @ViewBuilder private var frontTop: some View {
        SearchBoxButton("Find or open anything", action: find)
            .bareListRow()
        if !selecting {
            let covers = heldCovers ?? model.coverShelf
            if !covers.isEmpty { shelf(covers) }
        }
        FilterPills(ReaderFilter.libraryPills, selection: $filter) { pillTitle($0) }
            .padding(.horizontal, Space.s4)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        warnings
    }

    private func pillTitle(_ pill: ReaderFilter) -> String {
        let waiting = model.shared?.invites.count ?? 0
        return pill == .shared && waiting > 0 ? "\(pill.title) · \(waiting)" : pill.title
    }

    /// Everything, or one kind of it, under the journal.
    private var frontList: some View {
        List {
            frontTop
            switch filter {
            case .all:
                everything
            case .shared:
                EmptyCard("Sharing is unavailable", systemImage: "person.2.slash")
                    .bareListRow()
            case .journal:
                journalLink.modifier(CardRow())
            case .books, .docs, .articles:
                let shown = filter
                let found = model.entries(matching: shown, sortedBy: sort)
                if found.isEmpty {
                    EmptyCard(shown.emptyMessage, systemImage: shown == .books ? "book" : shown == .docs ? "doc.text" : "newspaper") {
                        HeaderPill("Add to the Reader") { adding = true }
                    }
                    .bareListRow()
                }
                ForEach(Array(found.enumerated()), id: \.element.id) { index, entry in
                    row(entry, showsLocation: true)
                        .glassGroupRow(GlassGroupPosition(index: index, count: found.count))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
    }

    @ViewBuilder private var everything: some View {
        let entries = model.frontEntries(sortedBy: sort)
        journalLink.readerFrontRow(divider: !entries.isEmpty).glassGroupRow(GlassGroupPosition(index: 0, count: entries.count + 1))
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            row(entry, takesDrops: true)
                .readerFrontRow(divider: index + 1 < entries.count)
                .glassGroupRow(GlassGroupPosition(index: index + 1, count: entries.count + 1))
        }
        if isEmptyLibrary {
            if !model.libraryRefreshFailed { emptyLibrary.bareListRow() }
        } else {
            if entries.isEmpty {
                EmptyCard("Start reading", systemImage: "book") {
                    HeaderPill("Add a book or file", isProminent: true) { adding = true }
                }
                .bareListRow()
            }
            privacyLines
        }
    }

    /// What someone has to know before trusting what's here, under the list so it never pushes it down.
    @ViewBuilder private var privacyLines: some View {
        if !model.isSynced {
            EncryptedLabel(detail: "Encrypted here. It can't be recovered on a new device yet.", systemImage: "iphone")
                .padding(.top, Space.s3)
                .bareListRow()
        }
        if hasDriveFolders {
            Text("Google Drive files stay in Google Drive. Google can read them.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .bareListRow()
        }
    }

    private var emptyLibrary: some View {
        EmptyCard(
            "Your library is empty", systemImage: "book",
            detail: model.isSynced
                ? "Encrypted before it leaves this device."
                : "Encrypted before it's stored, and can't be recovered on a new device yet."
        ) {
            HeaderPill("Add to library", isProminent: true) { adding = true }
        }
    }

    private var isEmptyLibrary: Bool {
        folder == nil && model.items.isEmpty && model.library.folders.isEmpty && model.trash.isEmpty && model.unreadable == 0 && !hasDriveFolders
    }

    @ViewBuilder private var warnings: some View {
        if listTop.unreadable > 0 {
            Label(unreadableText, systemImage: "lock.slash")
                .font(Typeface.caption)
                .foregroundStyle(theme.danger.color)
                .bareListRow()
        }
        if let drive = model.drive, let problem = listTop.driveProblem {
            StateBanner(problem, systemImage: "exclamationmark.triangle") {
                Task {
                    drive.problem = nil
                    await drive.load()
                }
            }
            .bareListRow()
        }
    }

    private var unreadableText: String {
        listTop.unreadable == 1
            ? "1 item can't be opened on this device."
            : "\(listTop.unreadable) items can't be opened on this device."
    }

    private var hasDriveFolders: Bool { !(model.drive?.links ?? []).isEmpty || !(model.drive?.elsewhere ?? []).isEmpty }

    private var folderList: some View {
        List {
            let entries = model.entries(in: folder, sortedBy: sort)
            if entries.isEmpty {
                EmptyCard("This folder is empty", systemImage: "folder") {
                    HeaderPill("Add to the Reader") { adding = true }
                }
                .bareListRow()
            }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                row(entry, takesDrops: true)
                    // The library sits as rows of one glass card, as on the canvas (2026-12-02).
                    .glassGroupRow(GlassGroupPosition(index: index, count: entries.count))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
    }

    private func route(for entry: ReaderItem) -> ReaderRoute {
        entry.kind == .folder ? .folder(entry.id) : .item(entry)
    }

    private func detail(for entry: ReaderItem) -> String {
        model.rowDetail(of: entry, sortedBy: sort, onFront: isTop)
    }

    /// One of the library's rows, with what can be done to it. A Drive one is changed in Google Drive.
    @ViewBuilder private func row(_ entry: LibraryEntry, showsLocation: Bool = false, takesDrops: Bool = false) -> some View {
        switch entry {
        case .item(let item) where selecting && item.kind != .journal:
            selectionRow(item)
        case .item(let item):
            let link = NavigationLink(value: route(for: item)) {
                ReaderRow(item: item, snippet: detail(for: item),
                          location: showsLocation ? model.library.location(of: item) : nil, model: model,
                          countsMarks: true, isDrive: model.isSampleDrive(item.id))
            }
            .accessibilityIdentifier(item.kind == .note && item.journal == nil ? "reader.document" : "reader.item")
            .swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(item) }
                Button("Move", systemImage: "folder") { moving = item }
            }
            .contextMenu { actions(for: item) }
            #if DEBUG
            .simultaneousGesture(TapGesture().onEnded {
                if item.kind == .note { WritingTiming.tappedRow(item.id) }
            })
            #endif
            if takesDrops {
                link.draggable(item.id.uuidString).modifier(FolderDropTarget(entry: item, model: model))
            } else {
                link
            }
        case .driveFolder, .driveFile:
            NavigationLink(value: model.route(for: entry)) {
                ReaderRow(item: entry.rowItem, snippet: model.driveDetail(of: entry), model: model, isDrive: true)
            }
            .contextMenu {
                sendActions(for: entry.id)
                driveActions
            }
        case .driveRecent:
            // Its folder isn't listed here, so it's found the way the home tile finds it.
            Button { model.requestedItem = entry.id } label: {
                HStack(spacing: Space.s2) {
                    ReaderRow(item: entry.rowItem, snippet: model.driveDetail(of: entry), model: model, isDrive: true)
                    Chevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                sendActions(for: entry.id)
                driveActions
            }
        }
    }

    @ViewBuilder private var driveActions: some View {
        if model.drive?.isAvailable == true {
            Button("Google Drive folders", systemImage: "externaldrive") { linkingDrive = true }
        }
    }

    /// The covers of the books opened last.
    private func shelf(_ covers: [ShelfEntry]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: Space.s3) {
                ForEach(covers) { entry in
                    // A menu of its own, not `.contextMenu`: a list gives its whole row one of those, so holding
                    // any cover acted on the first (2026-12-23).
                    Menu {
                        shelfActions(for: entry)
                    } label: {
                        ReaderBookArt(id: entry.id, title: entry.title, item: entry.coverItem, model: model)
                            .frame(width: Space.s8 + Space.s6, height: Space.s8 * 2)
                    } primaryAction: {
                        openFromShelf(entry)
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(entry.title)
                }
            }
            .padding(.vertical, Space.s2)
        }
        .contentMargins(.horizontal, Space.s4, for: .scrollContent)
        .scrollClipDisabled()
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private func shelfActions(for entry: ShelfEntry) -> some View {
        if let item = entry.localItem {
            actions(for: item)
        } else {
            Button("Open", systemImage: "book") { openFromShelf(entry) }
            sendActions(for: entry.id)
            driveActions
        }
    }

    private func openFromShelf(_ entry: ShelfEntry) {
        if let item = entry.localItem { path.append(.item(item)) } else { model.requestedItem = entry.id }
    }

    /// The m-item mockup's order.
    @ViewBuilder private func actions(for entry: ReaderItem) -> some View {
        if entry.canListen {
            Button("Listen", systemImage: "play.fill") { Task { await model.startListening(to: entry.id) } }
            Button("Add to Listen queue", systemImage: "text.badge.plus") { Task { await model.addToQueue(entry.id) } }
        }
        if entry.kind == .note, model.shared?.isAvailable == true {
            Button("Share…", systemImage: "square.and.arrow.up") { sharing = entry }
        }
        sendActions(for: entry.id)
        Button("Rename", systemImage: "pencil") {
            name = entry.title
            renaming = entry
        }
        Button("Move to folder", systemImage: "folder") { moving = entry }
        if entry.kind == .note, let article = entry.article {
            Button(article.publicationID == nil ? "Publish…" : "Publishing…", systemImage: "newspaper") {
                model.requestedArticleEditor = entry.id
                model.requestedItem = entry.id
            }
        }
        if entry.kind == .note || entry.kind == .file {
            if model.taskMaker != nil {
                Button("Add to Tasks", systemImage: "checklist") { model.addToTasks(entry, quote: nil) }
            }
            Button("Remind me", systemImage: "clock") {
                remindDraft = RemindMeDraft(
                    target: NotificationTarget(module: .reader, kind: "item", item: entry.id.uuidString),
                    title: entry.title.isEmpty ? "Untitled" : entry.title, source: "Reader"
                )
            }
            AskTotalityMenuButton(context: AIAskContext(id: entry.id.uuidString, module: .reader, allowsOneTimeRead: true))
        }
        Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(entry) }
    }

    /// The same two for anything in the Library, a Drive file included. A folder has neither.
    @ViewBuilder private func sendActions(for id: UUID) -> some View {
        if let file = model.attachment(for: id) {
            if chatSharePresenter != nil {
                Button(ShareWords.chat, systemImage: "bubble.left") { prepareChatShare(id) }
            }
            if groupFilePresenter != nil {
                Button("Add to a group", systemImage: "person.3") { groupFile = file }
            }
        }
    }

    private func prepareChatShare(_ id: UUID) {
        Task {
            do {
                chatShare = try await model.chatShare(of: id)
            } catch ReaderAttachmentError.tooLarge {
                model.notice = "Chats take files up to 64 MB. Add it to a group instead."
            } catch {
                model.notice = "This item couldn’t be read for sharing. Try again."
            }
        }
    }

    /// Only a folder with things in it asks, because anything deleted can be restored.
    private func requestDelete(_ entry: ReaderItem) {
        if entry.kind == .folder, !model.library.descendants(of: entry.id).isEmpty {
            deleting = entry
        } else {
            Task { await model.delete(entry) }
        }
    }
}

/// One row of the library on a quiet theme surface.
struct CardRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .itemCard()
            .listRowInsets(EdgeInsets(top: Space.s1, leading: Space.s4, bottom: Space.s1, trailing: Space.s4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Lets a folder take what's dragged onto it.
private struct FolderDropTarget: ViewModifier {
    let entry: ReaderItem
    let model: ReaderModel

    func body(content: Content) -> some View {
        if entry.kind == .folder {
            content.dropDestination(for: String.self) { ids, _ in
                let moved = ids.compactMap(UUID.init(uuidString:))
                Task {
                    for id in moved { await model.move(id: id, to: entry.id) }
                }
                return !moved.isEmpty
            }
        } else {
            content
        }
    }
}

/// Picks where something goes. A folder can't be chosen as its own destination.
struct ReaderMoveSheet: View {
    let entries: [ReaderItem]
    let library: ReaderLibrary
    let onChoose: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let deepestIndent = 6

    private struct Choice: Identifiable {
        let folder: ReaderItem
        let depth: Int
        var id: UUID { folder.id }
    }

    /// Every folder, each under its parent. Sync can bring any depth, so this doesn't recurse.
    private var choices: [Choice] {
        var found: [Choice] = []
        var waiting: [Choice] = []
        func queue(_ parent: UUID?, depth: Int) {
            waiting += library.contents(of: parent, sortedBy: .name).folders.reversed().map { Choice(folder: $0, depth: depth) }
        }
        queue(nil, depth: 1)
        while let next = waiting.popLast() {
            found.append(next)
            queue(next.folder.id, depth: next.depth + 1)
        }
        return found
    }

    var body: some View {
        let theme = Theme.current
        let parents = Set(entries.map { library.parent(of: $0) })
        let parent: UUID?? = parents.count == 1 ? parents.first : nil
        NavigationStack {
            List {
                row("Reader", systemImage: "books.vertical", depth: 0, destination: nil, isEnabled: parent != .some(nil),
                    position: GlassGroupPosition(index: 0, count: choices.count + 1))
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    row(
                        choice.folder.displayTitle, systemImage: "folder", depth: choice.depth, destination: choice.folder.id,
                        isEnabled: parent != .some(choice.folder.id) && entries.allSatisfy { library.canMove($0, to: choice.folder.id) },
                        position: GlassGroupPosition(index: index + 1, count: choices.count + 1)
                    )
                }
            }
            .contentMargins(.top, Space.s4, for: .scrollContent)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .sheetHeader(entries.count == 1 ? "Move \(entries[0].displayTitle)" : "Move \(entries.count) items", close: "Cancel", onClose: { dismiss() })
        }
        .tint(theme.accent.color)
    }

    private func row(_ title: String, systemImage: String, depth: Int, destination: UUID?, isEnabled: Bool, position: GlassGroupPosition) -> some View {
        Button {
            onChoose(destination)
            dismiss()
        } label: {
            Label(title, systemImage: systemImage)
                .font(Typeface.body)
                .padding(.leading, Space.s4 * CGFloat(min(depth, Self.deepestIndent)))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .glassGroupRow(position)
    }
}

extension ReaderItem {
    /// Something with words Listen can read: a doc, or a file that isn't a picture, a film or a sound.
    var canListen: Bool {
        guard kind == .note || kind == .file else { return false }
        guard let mime else { return true }
        return !["image/", "video/", "audio/"].contains { mime.hasPrefix($0) }
    }
}

#if DEBUG
extension ReaderFolderView {
    /// Opens the screen a mockup shows, for `-show reader -at NAME`.
    func applyDebugRoute() {
        guard folder == nil, let route = model.debugRoute else { return }
        model.debugRoute = nil
        switch route {
        case let name where ReaderModel.journalRoutes.contains(name):
            path = [.journal(nil)]
        case "add-read": adding = true
        case "importing":
            let file = URL(fileURLWithPath: "/sample")
            importOutcomes = (0..<12).map { LibraryImportOutcome(id: $0, url: file, name: "page-\($0 + 1).pdf", failure: nil) }
                + [LibraryImportOutcome(id: 12, url: file, name: "notes.pages", failure: "Can be kept, opens in Pages"),
                   LibraryImportOutcome(id: 13, url: file, name: "scan-7.pdf", failure: "The file is damaged")]
            showsImportDetails = true
        case "drive-add": sampleDrive = true
        case "drive": sampleDriveDoc = true
        case "read-search": path = [.find(nil)]
        case "read-trash": path = [.trash]
        case "shared": path = [.shared]
        case "doc-share", "shared-comments": path = [.shared, .sharedDoc("!sample-plan")]
        case "folder": path = [.folder(ReaderModel.debugFolderID)]
        case let route where ReaderModel.writingRoutes.contains(route) || route == "publish":
            // "warm" waits first, as a person does between opening the Reader and a doc, so timings show both.
            let wait = ProcessInfo.processInfo.arguments.contains("warm") ? 8.0 : 0
            Task {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if let doc = model.items.first(where: { $0.id == ReaderModel.writingSampleID }) { path = [.item(doc)] }
            }
        case "conflict": model.requestedConflict = ReaderModel.debugCopyID
        case let route where DebugPDF.routes.contains(route):
            if let sample = model.debugPDF { path = [.item(sample.item)] }
        default: break
        }
    }
}
#endif
