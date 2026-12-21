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
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s2)
            }
            content
                // On each folder's list, not on a document being read.
                .pullsToRefresh(with: model.refresher)
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        RefreshStatusLine(model.refresher)
                        if model.libraryRefreshFailed {
                            StateBanner(
                                "Couldn’t refresh the library", systemImage: "arrow.clockwise",
                                detail: "Showing your saved library."
                            ) { Task { await model.load() } }
                            .padding(.horizontal, Space.s4)
                            .padding(.vertical, Space.s2)
                        }
                    }
                }
        }
            .background(Backdrop())
            .navigationTitle(title)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .sheet(isPresented: $adding, onDismiss: {
                let action = pendingAdd
                pendingAdd = nil
                action?()
            }) { addSheet }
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
                // Load linked folders for the Drive filter.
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
            .background(Backdrop())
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
                addAction("New doc", "doc.badge.plus") { createDoc() }
                if isTop {
                    addAction("New article", "newspaper") { Task { _ = await model.openNewArticle() } }
                }
                addAction("New folder", "folder.badge.plus") { name = ""; namingFolder = true }
                addAction("Import files", "square.and.arrow.down") { importing = true }.disabled(importBatch != nil)
                if model.drive?.isAvailable == true {
                    addAction("Google Drive folders", "link") { linkingDrive = true }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .presentationDetents([.medium, .large])
    }

    private func addAction(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            adding = false
            pendingAdd = action
        } label: {
            Label(title, systemImage: symbol).font(Typeface.callout)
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
        Button("Reading typography", systemImage: "textformat.size") { showingTypography = true }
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
                    Button("Quick Switcher", systemImage: "bolt") { switching = true }
                        .keyboardShortcut("p", modifiers: .command)
                    AskTotalityMenuButton(context: AIAskContext(module: .reader))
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
                .padding(Space.s4)
                .frame(maxHeight: .infinity, alignment: .top)
        case .failed:
            ProblemCard(
                "Your Reader didn't open", systemImage: "exclamationmark.triangle",
                detail: "This device's storage couldn't be read. Close the Reader and try again."
            )
            .padding(Space.s4)
            .frame(maxHeight: .infinity, alignment: .top)
        case .ready where isTop && model.isSearching:
            searchResults
        case .ready where folder != nil && current == nil:
            ReaderMessage(
                systemImage: "folder.badge.questionmark",
                title: "This folder is gone",
                detail: "It was deleted or moved. Anything that was inside is at the top of your Reader, or in Recently Deleted."
            )
        case .ready where isEmptyLibrary && filter == .all:
            VStack(spacing: Space.s3) {
                shortcuts.padding(.horizontal, Space.s4)
                emptyLibrary
            }
        case .ready where isTop && filter == .shared:
            if let shared = model.shared { SharedDocsView(shared: shared) }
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
        return layout {
            journalLink.itemCard()
            if let shared = model.shared { sharedLink(shared).itemCard() }
        }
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
        .padding(.horizontal, Space.s4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var isEmptyLibrary: Bool {
        folder == nil && model.items.isEmpty && model.library.folders.isEmpty && model.trash.isEmpty && model.unreadable == 0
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
                ReaderMessage(systemImage: "magnifyingglass", title: "No matches")
            } else {
                let groups = Dictionary(grouping: model.hits) { ReaderFilter.searchGroup(for: $0.item) }
                List {
                    ForEach([ReaderFilter.books, .docs, .articles, .journal], id: \.self) { group in
                        if let hits = groups[group] {
                            Section(group.title) {
                                ForEach(hits) { hit in
                                    NavigationLink(value: ReaderRoute.item(hit.item)) {
                                        ReaderRow(item: hit.item, snippet: hit.snippet ?? detail(for: hit.item),
                                                  location: model.library.location(of: hit.item), model: model)
                                    }
                                    .modifier(CardRow())
                                }
                            }
                        }
                    }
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
            if isTop {
                shortcuts
                    .listRowInsets(EdgeInsets(top: Space.s2, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                status
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if isEmptyFolder && !isTop {
                Text(folder == nil ? "Nothing at the top level." : "This folder is empty")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !shelfFiles.isEmpty {
                sectionHeading("On your shelf").listRowBackground(Color.clear).listRowSeparator(.hidden)
                shelfGrid
                    .listRowInsets(EdgeInsets(top: Space.s2, leading: Space.s4, bottom: Space.s2, trailing: Space.s4))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if !isEmptyFolder {
                    sectionHeading("Files").listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            let entries = contents.folders + contents.items
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                NavigationLink(value: route(for: entry)) {
                    ReaderRow(item: entry, snippet: detail(for: entry), model: model)
                }
                // The library sits as rows of one glass card, as on the canvas (2026-12-02).
                .glassGroupRow(GlassGroupPosition(index: index, count: entries.count))
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { requestDelete(entry) }
                    Button("Move", systemImage: "folder") { moving = entry }
                }
                .contextMenu { actions(for: entry) }
                .draggable(entry.id.uuidString)
                .modifier(FolderDropTarget(entry: entry, model: model))
            }
            if isTop { trashLink }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, isTop ? Space.s6 : Metric.addButton + Space.s5, for: .scrollContent)
    }

    /// Books, docs, Drive, or the journal on their own, from the whole library.
    private var filtered: some View {
        List {
            switch filter {
            case .all, .shared:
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
                let shown = filter
                let found = model.library.matching(shown, sortedBy: sort)
                if found.isEmpty {
                    filterEmpty(shown.emptyMessage)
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

    private var shelfFiles: [ShelfEntry] {
        guard folder != nil else { return model.recentlyOpenedShelf.filter { $0.localItem != nil } }
        return model.library.contents(of: folder, sortedBy: .opened).items
            .filter { model.library.openingDate(of: $0) != nil }.prefix(6).map(ShelfEntry.item)
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(Typeface.headline)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    private var shelfGrid: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Space.s3) {
                ForEach(shelfFiles.prefix(6)) { entry in
                    Button {
                        if let item = entry.localItem { path.append(.item(item)) } else { model.requestedItem = entry.id }
                    } label: {
                        ShelfCover(entry: entry, model: model).frame(width: Space.s8 + Space.s6)
                    }
                    .buttonStyle(SoftPress())
                    .contextMenu { shelfActions(for: entry) }
                }
            }
        }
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
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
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
            .background(Backdrop())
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
