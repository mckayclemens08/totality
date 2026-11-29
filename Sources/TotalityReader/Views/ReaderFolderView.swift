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

    // Which way this device likes to look at things. These hold no content.
    @AppStorage("reader.sort") private var sort = ReaderSort.opened
    @AppStorage("reader.grid") private var showsGrid = false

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
    @State private var switching = false
    @State private var showingTypography = false
    @State private var importBatch: UUID?
    @State private var importStep: LibraryImportStep?
    @State private var importOutcomes: [LibraryImportOutcome] = []
    @State private var showsImportDetails = false
    @State private var filter = ReaderFilter.all

    private static let addButtonClearance = Metric.addButton + Space.s5

    private var theme: Theme { .current }
    private var current: ReaderItem? { folder.flatMap { id in model.library.folders.first { $0.id == id } } }
    private var title: String { current?.displayTitle ?? "Reader" }
    private var isTop: Bool { folder == nil }
    private var contents: (folders: [ReaderItem], items: [ReaderItem]) {
        model.library.contents(of: folder, sortedBy: sort)
    }

    var body: some View {
        content
            // On each folder's list, not on a document being read.
            .pullsToRefresh(with: model.refresher)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    RefreshStatusLine(model.refresher)
                    if model.libraryRefreshFailed {
                        HStack(spacing: Space.s2) {
                            Label("Couldn’t refresh. Showing your saved library.", systemImage: "arrow.clockwise")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                            Spacer(minLength: 0)
                            HeaderPill("Retry") { Task { await model.load() } }
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .background(theme.bg.color)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isTop { header } else { importFeedback.padding(.horizontal, Space.s4) }
            }
            .addButton(isTop && filter == .articles ? "New article" : "Add to the Reader") {
                if isTop && filter == .articles {
                    Task { _ = await model.openNewArticle() }
                } else {
                    adding = true
                }
            }
            .background(theme.bg.color)
            .navigationTitle(title)
            .toolbar { toolbar }
            #if os(iOS)
            // The top of the Reader draws its own header (redesign, 2026-11-17).
            .toolbar(isTop ? .hidden : .automatic, for: .navigationBar)
            #endif
            .confirmationDialog("Add to the Reader", isPresented: $adding) {
                Button("New doc") { createDoc() }
                if isTop {
                    Button("New article") { Task { _ = await model.openNewArticle() } }
                }
                Button("New folder") {
                    name = ""
                    namingFolder = true
                }
                Button("Import files") { importing = true }.disabled(importBatch != nil)
                if model.drive?.isAvailable == true {
                    Button("Google Drive folders") { linkingDrive = true }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    startImport(urls)
                } else if case .failure = result {
                    model.notice = "Those files couldn't be opened."
                }
            }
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
                Text("Everything inside stays in Recently Deleted for 30 days.")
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
                // Linked folders show on the top level as soon as the Reader opens.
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
                                .buttonStyle(SoftPress())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Space.s2)
            .background(theme.bg.color)
            .sheet(isPresented: $showsImportDetails) { importDetails }
        }
    }

    private var importDetails: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Import results").font(Typeface.title)
                Spacer()
                HeaderPill("Done") { showsImportDetails = false }
            }
            ScrollView {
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
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(Space.s4)
        .frame(minWidth: Space.s8 * 4, idealWidth: Space.s8 * 7, idealHeight: Space.s8 * 6)
        .background(theme.bg.color)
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

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !isTop {
            // In the bar, not the overflow, so iOS doesn't add its own outlined "more" button.
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: Space.s2) {
                    quickSwitcherButton
                    Menu { sortChoices } label: {
                        ToolbarGlyph(systemImage: "arrow.up.arrow.down").accessibilityLabel("Sort and view")
                    }
                }
            }
        }
    }

    private var quickSwitcherButton: some View {
        HeaderButton("Quick Switcher", systemImage: "bolt") { switching = true }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(isTop ? !path.isEmpty : path.last != folder.map(ReaderRoute.folder))
    }

    @ViewBuilder private var sortChoices: some View {
        Picker("Sort by", selection: $sort) {
            ForEach(ReaderSort.allCases, id: \.self) { order in
                Text(order.label).tag(order)
            }
        }
        Picker("View", selection: $showsGrid) {
            Label("List", systemImage: "list.bullet").tag(false)
            Label("Grid", systemImage: "square.grid.2x2").tag(true)
        }
        Button("Reading typography", systemImage: "textformat.size") { showingTypography = true }
    }

    /// The top of the Reader: Home, sort, search, the big title, and the filters.
    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                if let onClose {
                    HeaderButton("Home", systemImage: "circle.hexagongrid.fill", action: onClose)
                }
                Spacer(minLength: 0)
                AskTotalityButton(context: AIAskContext(id: "reader.home", module: .reader, title: "Reader"))
                quickSwitcherButton
                HeaderMenu("Sort and view", systemImage: "arrow.up.arrow.down") { sortChoices }
                HeaderButton(searching ? "Close search" : "Search the Reader", systemImage: searching ? "xmark" : "magnifyingglass") {
                    withMotion(Motion.snappy) {
                        if searching { model.query = "" }
                        searching.toggle()
                    }
                }
            }
            ScreenTitle("Reader")
            if searching || model.isSearching {
                SearchBox("Search titles and text", text: Bindable(model).query)
            }
            importFeedback
            if importBatch == nil, let importing = model.importing { ImportBar(progress: importing) }
            if !model.isSearching {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        ForEach(ReaderFilter.allCases, id: \.self) { option in
                            FilterPill(option.title, isSelected: filter == option) { filter = option }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    Menu {
                        Picker("Library filter", selection: $filter) {
                            ForEach(ReaderFilter.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Label(filter.title, systemImage: "line.3.horizontal.decrease.circle")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.accent.color)
                            .padding(.horizontal, Space.s3)
                            .frame(minHeight: Metric.headerButton)
                            .neumorphic(.subtle, in: Capsule())
                    }
                    .accessibilityLabel("Library filter")
                    .accessibilityValue(filter.title)
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .background(theme.bg.color)
    }

    private func createDoc() {
        Task {
            if let item = await model.newNote(in: folder) { path.append(.item(item)) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Opening your Reader")
                .font(Typeface.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ReaderMessage(
                systemImage: "exclamationmark.triangle",
                title: "Your Reader didn't open",
                detail: "This device's storage couldn't be read. Close the Reader and try again."
            )
        case .ready where folder == nil && model.isSearching:
            searchResults
        case .ready where folder != nil && current == nil:
            ReaderMessage(
                systemImage: "folder.badge.questionmark",
                title: "This folder is gone",
                detail: "It was deleted or moved. Anything that was inside is at the top of your Reader, or in Recently Deleted."
            )
        case .ready where isEmptyLibrary && filter == .all:
            VStack(spacing: Space.s3) {
                journalLink
                    .itemCard()
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s3)
                if let shared = model.shared {
                    sharedLink(shared)
                        .itemCard()
                        .padding(.horizontal, Space.s4)
                }
                emptyLibrary
            }
        case .ready where isTop && filter != .all:
            filtered
        case .ready:
            VStack(alignment: .leading, spacing: 0) {
                if folder != nil { breadcrumbs }
                if showsGrid { grid } else { list }
            }
        }
    }

    /// The journal, pinned at the top of the Reader (issue 128).
    private var journalLink: some View {
        NavigationLink(value: ReaderRoute.journal(nil)) {
            JournalRow(model: model)
        }
        .buttonStyle(.plain)
    }

    /// Shared docs (issue 228), under the journal.
    private func sharedLink(_ shared: SharedDocsModel) -> some View {
        NavigationLink(value: ReaderRoute.shared) {
            SharedDocsRow(shared: shared)
        }
        .buttonStyle(.plain)
    }

    private var emptyLibrary: some View {
        ReaderMessage(
            systemImage: "book",
            title: "Nothing here yet",
            detail: model.isSynced
                ? "Write a doc, or import a PDF, EPUB, or Word file. Everything is encrypted before it leaves this device."
                : "Write a doc, or import a PDF, EPUB, or Word file. Everything is encrypted before it's stored, and can't be recovered on a new device yet."
        )
    }

    private var isEmptyLibrary: Bool {
        folder == nil && (model.drive.map { $0.links.isEmpty && $0.elsewhere.isEmpty } ?? true) && model.items.isEmpty && model.library.folders.isEmpty && model.trash.isEmpty && model.unreadable == 0
    }

    private var breadcrumbs: some View {
        let crumbs = model.library.path(to: folder)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s1) {
                Button("Reader") { path = [] }
                ForEach(Array(crumbs.dropLast().enumerated()), id: \.element.id) { index, crumb in
                    Image(systemName: "chevron.right")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityHidden(true)
                    Button(crumb.displayTitle) {
                        path = crumbs.prefix(index + 1).map { .folder($0.id) }
                    }
                }
            }
            .font(Typeface.caption)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
        }
    }

    private var searchResults: some View {
        Group {
            if model.hits.isEmpty {
                ReaderMessage(systemImage: "magnifyingglass", title: "No matches", detail: "Search looks through names and the text of your docs and files.")
            } else {
                List(model.hits) { hit in
                    NavigationLink(value: ReaderRoute.item(hit.item)) {
                        ReaderRow(item: hit.item, snippet: hit.snippet ?? detail(for: hit.item),
                                  location: model.library.location(of: hit.item), model: model)
                    }
                    .modifier(CardRow())
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if model.unreadable > 0 {
            Label(unreadableText, systemImage: "lock.slash")
                .font(Typeface.caption)
                .foregroundStyle(theme.danger.color)
        }
        Label(
            model.isSynced ? "Encrypted, and backed up by sync." : "Encrypted here. It can't be recovered on a new device yet.",
            systemImage: model.isSynced ? "lock" : "iphone"
        )
        .font(Typeface.caption)
        .foregroundStyle(theme.textSecondary.color)
    }

    private var unreadableText: String {
        model.unreadable == 1
            ? "1 item can't be opened on this device."
            : "\(model.unreadable) items can't be opened on this device."
    }

    private var isEmptyFolder: Bool {
        contents.folders.isEmpty && contents.items.isEmpty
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
            if let front = continueEntry {
                ContinueCard(entry: front, model: model).modifier(CardRow())
                    .contextMenu { shelfActions(for: front) }
            }
            if folder == nil {
                journalLink
                    .modifier(CardRow())
                if let shared = model.shared { sharedLink(shared).modifier(CardRow()) }
                status
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if isTop, let drive = model.drive, !drive.links.isEmpty || !drive.elsewhere.isEmpty {
                sectionHeading("Google Drive folders").listRowBackground(Color.clear).listRowSeparator(.hidden)
                DriveLinksSection(drive: drive)
            }
            if isEmptyFolder {
                Text(folder == nil ? "Nothing at the top level." : "This folder is empty. Add a doc, or import a file here.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if isTop && !shelfFiles.isEmpty {
                sectionHeading("On your shelf").listRowBackground(Color.clear).listRowSeparator(.hidden)
                shelfGrid
                    .listRowInsets(EdgeInsets(top: Space.s1, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if !isEmptyFolder {
                    sectionHeading("Library").listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            ForEach(contents.folders + contents.items) { entry in
                NavigationLink(value: route(for: entry)) {
                    ReaderRow(item: entry, snippet: detail(for: entry), model: model)
                }
                .modifier(CardRow())
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(entry) }
                    Button("Move", systemImage: "folder") { moving = entry }
                }
                .contextMenu { actions(for: entry) }
                .draggable(entry.id.uuidString)
                .modifier(FolderDropTarget(entry: entry, model: model))
            }
            if folder == nil { trashLink }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Room above the + button for the last row.
        .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
    }

    /// Books, docs, Drive, or the journal on their own, from the whole library.
    private var filtered: some View {
        List {
            switch filter {
            case .all:
                EmptyView()
            case .journal:
                journalLink.modifier(CardRow())
            case .drive:
                if let drive = model.drive {
                    DriveLinksSection(drive: drive)
                    if drive.isAvailable {
                        Button("Link Google Drive folders", systemImage: "link") { linkingDrive = true }
                            .font(Typeface.callout)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } else {
                    filterEmpty("Google Drive isn't set up on this device.")
                }
            case .books, .docs, .articles:
                let found = model.library.matching(filter, sortedBy: sort)
                if found.isEmpty {
                    filterEmpty(filter.emptyMessage)
                }
                ForEach(found) { entry in
                    NavigationLink(value: route(for: entry)) {
                        ReaderRow(item: entry, snippet: detail(for: entry),
                                  location: model.library.location(of: entry), model: model)
                    }
                    .modifier(CardRow())
                    .contextMenu { actions(for: entry) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
    }

    private func filterEmpty(_ text: String) -> some View {
        Text(text)
            .font(Typeface.body)
            .foregroundStyle(theme.textSecondary.color)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private var continueEntry: ShelfEntry? {
        guard isTop, let front = model.frontOfShelf, !front.isFolder else { return nil }
        return front
    }

    private var shelfFiles: [ShelfEntry] { model.recentlyOpenedShelf }

    private var shelfGrid: some View {
        LazyVGrid(columns: [
            GridItem(.flexible(), spacing: Space.s2),
            GridItem(.flexible(), spacing: Space.s2)
        ], spacing: Space.s2) {
            ForEach(shelfFiles) { entry in
                shelfFile(entry)
                    .buttonStyle(.plain)
                    .contextMenu { shelfActions(for: entry) }
            }
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(Typeface.headline)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func shelfFile(_ entry: ShelfEntry) -> some View {
        if let item = entry.localItem {
            NavigationLink(value: ReaderRoute.item(item)) { shelfCard(entry) }
        } else {
            Button { model.requestedItem = entry.id } label: { shelfCard(entry) }
        }
    }

    private func shelfCard(_ entry: ShelfEntry) -> some View {
        ShelfFileCard(entry: entry, model: model)
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let front = continueEntry {
                    ContinueCard(entry: front, model: model).itemCard()
                        .contextMenu { shelfActions(for: front) }
                }
                if folder == nil {
                    journalLink.itemCard()
                    if let shared = model.shared { sharedLink(shared).itemCard() }
                    status
                }
                if isTop, let drive = model.drive, !drive.links.isEmpty || !drive.elsewhere.isEmpty {
                    sectionHeading("Google Drive folders")
                    VStack(alignment: .leading, spacing: Space.s2) { DriveLinksSection(drive: drive) }
                        .buttonStyle(.plain)
                }
                if isEmptyFolder {
                    Text(folder == nil ? "Nothing at the top level." : "This folder is empty. Add a doc, or import a file here.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if isTop && !shelfFiles.isEmpty {
                    sectionHeading("On your shelf")
                    shelfGrid
                    if !isEmptyFolder { sectionHeading("Library") }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Space.s8 * 2 + Space.s5), spacing: Space.s4)], spacing: Space.s4) {
                    ForEach(contents.folders + contents.items) { entry in
                        NavigationLink(value: route(for: entry)) {
                            ReaderTile(item: entry, detail: detail(for: entry), model: model)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { actions(for: entry) }
                        .draggable(entry.id.uuidString)
                        .modifier(FolderDropTarget(entry: entry, model: model))
                    }
                }
                if folder == nil { trashLink }
            }
            .padding(Space.s4)
        }
        .contentMargins(.bottom, Self.addButtonClearance, for: .scrollContent)
    }

    private var trashLink: some View {
        NavigationLink(value: ReaderRoute.trash) {
            Label(model.trash.isEmpty ? "Recently Deleted" : "Recently Deleted (\(model.trash.count))", systemImage: "trash")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private func shelfActions(for entry: ShelfEntry) -> some View {
        if let item = entry.localItem { actions(for: item) }
    }

    @ViewBuilder private func actions(for entry: ReaderItem) -> some View {
        Button("Rename", systemImage: "pencil") {
            name = entry.title
            renaming = entry
        }
        Button("Move", systemImage: "folder") { moving = entry }
        if entry.kind == .note, model.shared?.isAvailable == true {
            Button("Share…", systemImage: "person.badge.plus") { sharing = entry }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(entry) }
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
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.current.surface.color, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .listRowInsets(EdgeInsets(top: Space.s1, leading: Space.s4, bottom: Space.s1, trailing: Space.s4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// What was opened last, with Read and Listen, at the top of the Reader.
private struct ShelfFileCard: View {
    let entry: ShelfEntry
    let model: ReaderModel
    @State private var place: ReadingPlace?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Space.s2))

        return layout {
            ReaderCover(systemImage: entry.systemImage, isAccent: false, width: 46, height: 64,
                        toneID: entry.id, item: entry.localItem, model: model)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(entry.title)
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                Text(ReaderModel.whereYouAre(place) ?? entry.typeName)
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                if let progress {
                    ProgressView(value: progress)
                        .tint(theme.accent.color)
                        .accessibilityLabel("Reading progress")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Space.s2)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(theme.surface.color, in: shape)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .task(id: entry.id) {
            place = nil
            guard let item = entry.localItem else { return }
            place = await model.places?.place(of: item.id)
        }
    }

    private var progress: Double? {
        switch place?.spot {
        case .book(_, let progress)?, .doc(let progress, _)?:
            return progress.isFinite && progress > 0 ? min(progress, 1) : nil
        default:
            return nil
        }
    }
}

private struct ContinueCard: View {
    let entry: ShelfEntry
    let model: ReaderModel

    var body: some View {
        let theme = Theme.current
        HStack(alignment: .top, spacing: Space.s4) {
            ReaderCover(systemImage: entry.systemImage, isAccent: true, width: Space.s8 + Space.s5,
                        height: Space.s8 * 2 - Space.s3, toneID: entry.id, item: entry.localItem, model: model)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(model.homeIsListening ? "Listening" : "Continue Reading")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.accent.color)
                Text(entry.title)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                Text([entry.typeName, model.homePlace].compactMap { $0 }.joined(separator: " · "))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                Spacer(minLength: Space.s2)
                HStack(spacing: Space.s2) {
                    HeaderPill("Read", isProminent: true) { model.requestedItem = entry.id }
                    if model.homeCanListen {
                        HeaderPill(model.homeIsListening ? "Playing" : "Listen", systemImage: "headphones") {
                            Task { await model.playFromHome() }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: entry.id) { await model.loadHomePlace() }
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

/// One item in the grid view.
struct ReaderTile: View {
    let item: ReaderItem
    let detail: String
    let model: ReaderModel

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            ReaderCover(systemImage: item.systemImage, isAccent: item.kind == .folder,
                        toneID: item.kind == .folder ? nil : item.id, item: item, model: model)
            Spacer(minLength: Space.s3)
            Text(item.displayTitle)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(detail)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, minHeight: Space.s8 * 2, alignment: .leading)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
        .accessibilityElement(children: .combine)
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
                row("Reader", systemImage: "books.vertical", depth: 0, destination: nil, isEnabled: parent != nil)
                ForEach(choices) { choice in
                    row(
                        choice.folder.displayTitle, systemImage: "folder", depth: choice.depth, destination: choice.folder.id,
                        isEnabled: parent != choice.folder.id && library.canMove(entry, to: choice.folder.id)
                    )
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(theme.bg.color)
            .navigationTitle("Move \(entry.displayTitle)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .tint(theme.accent.color)
    }

    private func row(_ title: String, systemImage: String, depth: Int, destination: UUID?, isEnabled: Bool) -> some View {
        Button {
            onChoose(destination)
            dismiss()
        } label: {
            Label(title, systemImage: systemImage)
                .font(Typeface.body)
                .padding(.leading, Space.s4 * CGFloat(min(depth, Self.deepestIndent)))
        }
        .disabled(!isEnabled)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}
