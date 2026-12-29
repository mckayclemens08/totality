import SwiftUI
import TotalityCore
import TotalityUI

/// One level of the library, or the top of it. Folders come first, then everything else.
struct ReaderFolderView: View {
    let folder: UUID?
    let model: ReaderModel
    @Binding var path: [ReaderRoute]
    @Binding var searching: Bool
    let onClose: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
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
    @State private var adding = false
    @State private var pendingAdd: (() -> Void)?
    @State private var switching = false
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

    private static let addButtonClearance = Metric.addButton + Space.s5

    private var theme: Theme { .current }
    private var current: ReaderItem? { folder.flatMap { id in model.library.folders.first { $0.id == id } } }
    private var isTop: Bool { folder == nil }
    private var title: String { isTop ? "Library" : current?.displayTitle ?? "Folder" }
    private var back: (() -> Void)? {
        if isTop { return onClose }
        return { if !path.isEmpty { path.removeLast() } }
    }
    private var contents: (folders: [ReaderItem], items: [ReaderItem]) {
        model.library.contents(of: folder, sortedBy: sort)
    }

    var body: some View {
        // The header sits above the list rather than over it, so the list stops at its edge and the page's
        // one backdrop runs behind both without a seam (2026-12-02).
        VStack(spacing: 0) {
            header
            if isTop && !searching && !model.isSearching {
                FilterPills(ReaderFilter.libraryPills, selection: $filter) { $0.title }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
            }
            content
                // On each folder's list, not on a document being read.
                .pullsToRefresh(with: model.refresher)
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: Space.s2) {
                        if isOffline {
                            OfflineLine()
                                .padding(.horizontal, Space.s4)
                        }
                        RefreshStatusLine(model.refresher)
                        if model.libraryRefreshFailed {
                            FailedRefreshCard(
                                hasSaved: !model.library.items.isEmpty || !model.library.folders.isEmpty,
                                "Couldn’t refresh the library"
                            ) { Task { await model.load() } }
                            .padding(.horizontal, Space.s4)
                        }
                    }
                    .padding(.vertical, (isOffline || model.libraryRefreshFailed) ? Space.s2 : 0)
                }
        }
            .background(Backdrop())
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
            .sheet(isPresented: $switching) {
                QuickSwitcherView(library: model.library) { entry in
                    switching = false
                    if entry.kind == .folder {
                        path = model.library.path(to: entry.id).map { .folder($0.id) }
                    } else {
                        path.append(.item(entry))
                    }
                } onSearch: { query in
                    switching = false
                    searching = true
                    model.query = query
                    path = []
                }
            }
            .sheet(isPresented: $showingTypography) { ReadingTypographySheet() }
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
            .sheet(isPresented: $linkingDrive) {
                if let drive = model.drive { DriveLinkSheet(model: drive) }
            }
            .task {
                // Linked folders sit with the library's own.
                if folder == nil { await model.drive?.load() }
            }
            .sheet(item: $moving) { entry in
                ReaderMoveSheet(entry: entry, library: model.library) { destination in
                    Task { await model.move(entry, to: destination) }
                }
            }
    }

    private func startImport(_ urls: [URL]) {
        guard importBatch == nil, !urls.isEmpty else { return }
        let batch = UUID()
        importBatch = batch
        importOutcomes = []
        Task {
            await model.importLibraryFiles(urls, into: folder) { step in
                guard importBatch == batch, step.index == importOutcomes.count else { return }
                if let previous = importStep, previous.index == step.index,
                   step.file.fraction < 1, step.file.fraction - previous.file.fraction < 0.01 {
                    return
                }
                importStep = step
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
            .sheet(isPresented: $showsImportDetails) { importDetails }
        }
    }

    private var importDetails: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ModuleHeader("Import results", backTitle: "Close", onBack: { showsImportDetails = false })
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s3) {
                    ForEach(importOutcomes) { outcome in
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(outcome.name).font(Typeface.headline)
                            Label(outcome.failure ?? "Added", systemImage: outcome.failure == nil ? "checkmark" : "exclamationmark.triangle")
                                .font(Typeface.caption)
                                .foregroundStyle(outcome.failure == nil ? theme.success.color : theme.danger.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .topScrollFade()
        }
        .foregroundStyle(theme.textPrimary.color)
        .headerPageInsets()
        .frame(minWidth: Space.s8 * 4, idealWidth: Space.s8 * 7, idealHeight: Space.s8 * 6)
        .background(Backdrop())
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
                addAction("New doc", "doc.badge.plus") { createDoc() }
                if isTop {
                    addAction("New article", "newspaper") { Task { _ = await model.openNewArticle() } }
                }
                addAction("New folder", "folder.badge.plus") { name = ""; namingFolder = true }
                addAction(AttachSource.files.title, AttachSource.files.systemImage) { importing = true }.disabled(importBatch != nil)
                if model.drive?.isAvailable == true {
                    addAction(AttachSource.drive.title, AttachSource.drive.systemImage) { linkingDrive = true }
                }
            }
            .headerPageInsets()
        }
        .background(Backdrop())
        .halfSheet()
    }

    private func addAction(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            adding = false
            pendingAdd = action
        } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: symbol).font(Typeface.body).fixedIcon().frame(width: Space.s5).accessibilityHidden(true)
                Text(title)
            }
            .font(Typeface.callout)
            .frame(maxWidth: .infinity, alignment: .leading).itemCard()
        }
        .buttonStyle(SoftPress())
    }

    @ViewBuilder private var sortChoices: some View {
        Picker("Sort by", selection: $sort) {
            ForEach(ReaderSort.allCases, id: \.self) { order in
                Text(order.label).tag(order)
            }
        }
        Button("Text settings", systemImage: "textformat.size") { showingTypography = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ModuleHeader(title, onBack: back) {
                HeaderButton("Search", systemImage: "magnifyingglass") {
                    if isTop {
                        withMotion(Motion.snappy) {
                            if searching || model.isSearching { model.query = ""; searching = false }
                            else { searching = true }
                        }
                    } else { switching = true }
                }
                HeaderMenu("More", systemImage: "ellipsis") {
                    AskTotalityMenuButton(context: AIAskContext(module: .reader))
                    Divider()
                    Button("Quick switcher", systemImage: "bolt") { switching = true }
                        .keyboardShortcut("p", modifiers: .command)
                    Divider()
                    sortChoices
                }
                HeaderButton("Add to the Reader", systemImage: "plus") { adding = true }
            }
            if isTop && (searching || model.isSearching) {
                SearchBox("Search titles and text", text: Bindable(model).query)
            }
            importFeedback
            if importBatch == nil, let importing = model.importing { ImportBar(progress: importing) }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    private func createDoc() {
        Task {
            if let item = await model.newNote(in: folder) { path.append(.item(item)) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            LoadingCard("Reader", status: "Opening your library")
                .statePage()
        case .failed:
            ProblemCard(
                "Your Reader didn't open", systemImage: "exclamationmark.triangle",
                detail: "This device's storage couldn't be read. Close the Reader and try again."
            )
            .statePage()
        case .ready where isTop && model.isSearching:
            searchResults
        case .ready where folder != nil && current == nil:
            ReaderMessage(
                systemImage: "folder.badge.questionmark",
                title: "This folder is gone",
                detail: "It was deleted or moved. Anything that was inside is at the top of your Reader, or in Recently deleted."
            )
        case .ready where isEmptyLibrary && filter == .all:
            if !model.libraryRefreshFailed {
                VStack(spacing: Space.s3) {
                    shortcuts.padding(.horizontal, Space.s4)
                    emptyLibrary
                }
            } else {
                Spacer()
            }
        case .ready where isTop && filter == .shared:
            if let shared = model.shared { SharedDocsList(shared: shared) }
            else { ReaderMessage(systemImage: "person.2.slash", title: "Sharing is unavailable") }
        case .ready where isTop && filter != .all:
            filtered
        case .ready:
            VStack(alignment: .leading, spacing: 0) {
                if folder != nil { breadcrumbs }
                list
            }
        }
    }

    private var shortcuts: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.s3)) : AnyLayout(HStackLayout(spacing: Space.s3))
        // Side by side they're as tall as each other, whichever has the longer line.
        return layout {
            journalLink.frame(maxHeight: .infinity).itemCard()
            if let shared = model.shared { sharedLink(shared).frame(maxHeight: .infinity).itemCard() }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The journal, pinned at the top of the Reader (issue 128).
    private var journalLink: some View {
        Button { path.append(.journal(nil)) } label: {
            JournalRow(model: model)
        }
        .buttonStyle(.plain)
    }

    /// Shared docs (issue 228), under the journal.
    private func sharedLink(_ shared: SharedDocsModel) -> some View {
        Button { path.append(.shared) } label: {
            SharedDocsRow(shared: shared)
        }
        .buttonStyle(.plain)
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
        .statePage(top: 0)
    }

    private var isEmptyLibrary: Bool {
        folder == nil && model.items.isEmpty && model.library.folders.isEmpty && model.trash.isEmpty && model.unreadable == 0 && !hasDriveFolders
    }

    private var breadcrumbs: some View {
        let crumbs = model.library.path(to: folder)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s1) {
                crumbButton("Library") { path = [] }
                ForEach(Array(crumbs.dropLast().enumerated()), id: \.element.id) { index, crumb in
                    Image(systemName: "chevron.right")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityHidden(true)
                    crumbButton(crumb.displayTitle) {
                        path = crumbs.prefix(index + 1).map { .folder($0.id) }
                    }
                }
            }
            .font(Typeface.caption)
            .padding(.horizontal, Space.s4)
        }
    }

    private func crumbButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(minHeight: Metric.headerButton).contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    private var searchResults: some View {
        Group {
            if model.hits.isEmpty, model.driveHits.isEmpty, model.searched != model.query {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.searchFailed {
                EmptyCard("Search didn't finish", systemImage: "exclamationmark.magnifyingglass") {
                    HeaderPill("Try again") { Task { await model.search() } }
                }
                .statePage()
            } else if model.hits.isEmpty, model.driveHits.isEmpty {
                EmptyCard("No matches", systemImage: "magnifyingglass") { searchInsideDrive }
                    .statePage()
            } else {
                let groups = Dictionary(grouping: model.hits) { ReaderFilter.searchGroup(for: $0.item) }
                List {
                    ForEach([ReaderFilter.books, .docs, .articles, .journal], id: \.self) { group in
                        let hits = groups[group] ?? []
                        let files = model.driveHits.filter { (LibraryEntry.filter(for: $0.entry) ?? .docs) == group }
                        if !hits.isEmpty || !files.isEmpty {
                            ListHeading(group.title)
                            ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                                NavigationLink(value: ReaderRoute.item(hit.item)) {
                                    ReaderRow(item: hit.item, snippet: hit.snippet ?? detail(for: hit.item),
                                              location: model.library.location(of: hit.item), model: model)
                                }
                                .glassGroupRow(GlassGroupPosition(index: index, count: hits.count + files.count))
                            }
                            ForEach(Array(files.enumerated()), id: \.element.entry.id) { index, found in
                                let file = LibraryEntry.driveFile(DriveListedFile(account: found.account, folderID: found.folders.first ?? "", entry: found.entry))
                                // Its folders are read down to it first, so it goes by the search result's own ID.
                                Button { model.requestedDriveHit = DriveSearcher.itemID(found) } label: {
                                    ReaderRow(item: file.rowItem, snippet: model.driveDetail(of: file), model: model)
                                }
                                .buttonStyle(.plain)
                                .glassGroupRow(GlassGroupPosition(index: hits.count + index, count: hits.count + files.count))
                            }
                        }
                    }
                    searchInsideDrive.padding(.top, Space.s2).bareListRow()
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
            }
        }
    }

    /// Asking Google about what's inside files sends it the words, so it's a choice.
    @ViewBuilder private var searchInsideDrive: some View {
        if !(model.drive?.links ?? []).isEmpty, model.askedGoogle != model.query {
            HeaderPill("Search inside Google Drive files", systemImage: "externaldrive") {
                Task { await model.searchInsideDrive() }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if model.unreadable > 0 {
            Label(unreadableText, systemImage: "lock.slash")
                .font(Typeface.caption)
                .foregroundStyle(theme.danger.color)
        }
        EncryptedLabel(
            detail: model.isSynced ? "Encrypted, and backed up each time it syncs." : "Encrypted here. It can't be recovered on a new device yet.",
            systemImage: model.isSynced ? "lock" : "iphone"
        )
        if isTop, hasDriveFolders {
            Text("Google Drive files stay in Google Drive. Google can read them.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        if let drive = model.drive, let problem = drive.problem {
            StateBanner(problem, systemImage: "exclamationmark.triangle") {
                Task {
                    drive.problem = nil
                    await drive.load()
                }
            }
        }
    }

    private var unreadableText: String {
        model.unreadable == 1
            ? "1 item can't be opened on this device."
            : "\(model.unreadable) items can't be opened on this device."
    }

    private var hasDriveFolders: Bool { !(model.drive?.links ?? []).isEmpty || !(model.drive?.elsewhere ?? []).isEmpty }

    private var isEmptyFolder: Bool {
        contents.folders.isEmpty && contents.items.isEmpty && !(isTop && hasDriveFolders)
    }

    private func route(for entry: ReaderItem) -> ReaderRoute {
        entry.kind == .folder ? .folder(entry.id) : .item(entry)
    }

    private func detail(for entry: ReaderItem) -> String {
        guard entry.kind == .folder else { return entry.detail(on: model.library.date(of: entry, sortedBy: sort)) }
        let count = insideCount(entry)
        return count == 1 ? "1 item" : "\(count) items"
    }

    private var list: some View {
        List {
            if isTop {
                shortcuts
                    .listRowInsets(EdgeInsets(top: 0, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                VStack(alignment: .leading, spacing: Space.s1) { status }
                    .bareListRow()
            }
            if isEmptyFolder {
                EmptyCard(isTop ? "Start reading" : "This folder is empty", systemImage: isTop ? "book" : "folder") {
                    HeaderPill(isTop ? "Add a book or file" : "Add to the Reader", isProminent: isTop) { adding = true }
                }
                    .bareListRow()
            }
            if !shelfFiles.isEmpty {
                ListHeading("On your shelf")
                shelfGrid
                    .listRowInsets(EdgeInsets(top: Space.s2, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if !isEmptyFolder {
                    ListHeading("Files")
                }
            }
            let entries = model.entries(in: folder, sortedBy: sort)
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                row(entry, takesDrops: true)
                    // The library sits as rows of one glass card, as on the canvas (2026-12-02).
                    .glassGroupRow(GlassGroupPosition(index: index, count: entries.count))
            }
            if isTop { trashLink }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, isTop ? Space.s6 : Metric.addButton + Space.s5, for: .scrollContent)
    }

    /// One of the library's rows, with what can be done to it. A Drive one is changed in Google Drive.
    @ViewBuilder private func row(_ entry: LibraryEntry, showsLocation: Bool = false, takesDrops: Bool = false) -> some View {
        switch entry {
        case .item(let item):
            let link = NavigationLink(value: route(for: item)) {
                ReaderRow(item: item, snippet: detail(for: item),
                          location: showsLocation ? model.library.location(of: item) : nil, model: model)
            }
            .swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(item) }
                Button("Move", systemImage: "folder") { moving = item }
            }
            .contextMenu { actions(for: item) }
            if takesDrops {
                link.draggable(item.id.uuidString).modifier(FolderDropTarget(entry: item, model: model))
            } else {
                link
            }
        case .driveFolder, .driveFile:
            NavigationLink(value: model.route(for: entry)) {
                ReaderRow(item: entry.rowItem, snippet: model.driveDetail(of: entry), model: model)
            }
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

    /// Books, docs, articles or the journal on their own, wherever they're kept.
    private var filtered: some View {
        List {
            switch filter {
            case .all, .shared:
                EmptyView()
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

    private var shelfFiles: [ShelfEntry] {
        folder == nil ? model.recentlyOpenedShelf : model.localRecentlyOpenedShelf(in: folder)
    }

    private var shelfGrid: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Space.s3) {
                ForEach(shelfFiles.prefix(6)) { entry in
                    // A menu of its own, not `.contextMenu`: a list gives its whole row one of those, so holding
                    // any cover acted on the first (2026-12-23).
                    Menu {
                        shelfActions(for: entry)
                    } label: {
                        ShelfCover(entry: entry, model: model).frame(width: Space.s8 + Space.s6)
                    } primaryAction: {
                        openFromShelf(entry)
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(entry.title)
                }
            }
        }
    }

    private var trashLink: some View {
        HeaderPill(model.trash.isEmpty ? "Recently deleted" : "Recently deleted (\(model.trash.count))", systemImage: "trash") {
            path.append(.trash)
        }
        .padding(.top, Space.s2)
        .bareListRow()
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

    @ViewBuilder private func actions(for entry: ReaderItem) -> some View {
        if entry.kind == .note, let article = entry.article {
            Button(article.publicationID == nil ? "Publish…" : "Publishing…", systemImage: "newspaper") {
                model.requestedArticleEditor = entry.id
                model.requestedItem = entry.id
            }
        }
        Button("Rename", systemImage: "pencil") {
            name = entry.title
            renaming = entry
        }
        Button("Move", systemImage: "folder") { moving = entry }
        if entry.kind == .note, model.shared?.isAvailable == true {
            Button("Share…", systemImage: "person.badge.plus") { sharing = entry }
        }
        sendActions(for: entry.id)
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
private struct ReaderMoveSheet: View {
    let entry: ReaderItem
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
        let parent = library.parent(of: entry)
        NavigationStack {
            List {
                row("Reader", systemImage: "books.vertical", depth: 0, destination: nil, isEnabled: parent != nil,
                    position: GlassGroupPosition(index: 0, count: choices.count + 1))
                ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                    row(
                        choice.folder.displayTitle, systemImage: "folder", depth: choice.depth, destination: choice.folder.id,
                        isEnabled: parent != choice.folder.id && library.canMove(entry, to: choice.folder.id),
                        position: GlassGroupPosition(index: index + 1, count: choices.count + 1)
                    )
                }
            }
            .contentMargins(.top, Space.s4, for: .scrollContent)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .sheetHeader("Move \(entry.displayTitle)", close: "Cancel", onClose: { dismiss() })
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

/// One book or doc on the shelf: its cover, then its name.
private struct ShelfCover: View {
    let entry: ShelfEntry
    let model: ReaderModel

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            GeometryReader { geometry in
                ReaderCover(systemImage: entry.systemImage, isAccent: entry.localItem?.isBook ?? false,
                            width: geometry.size.width, height: geometry.size.height,
                            toneID: entry.localItem?.id ?? entry.id, item: entry.coverItem, model: model)
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            Text(entry.title)
                .font(Typeface.caption.weight(.medium))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
