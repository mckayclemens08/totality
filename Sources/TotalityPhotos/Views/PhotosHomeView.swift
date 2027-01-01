import PhotosUI
import SwiftUI
import TotalityCore
import TotalityUI
#if os(iOS)
import AVFoundation
#endif

/// The library: every photo, newest first, by month. Add opens Apple's picker, which asks for no access
/// to the photo library. Only what the person picks is read.
public struct PhotosHomeView: View {
    @Bindable private var model: PhotosModel
    private let onClose: (() -> Void)?
    private let onOpenAccount: (() -> Void)?
    @State private var picked: [PhotosPickerItem] = []
    @State private var viewing: Viewing?
    @State private var tab = Tab.library
    @State private var path: [PhotosModel.Scope] = []
    @State private var showingSync = false
    @State private var showingGoogle = false
    @State private var showingPicker = false
    @State private var query = ""
    /// The search page: the field stays put and the pills give way to results.
    @State private var searching = false
    @FocusState private var searchFocused: Bool
    @State private var namingAlbum = false
    @State private var choosingSource = false
    @State private var chosenSource: AddPhotosSheet.Source?
    @State private var usingCamera = false
    @State private var cameraRefused = false
    @Environment(\.openURL) private var openURL
    /// Set while Select is on.
    @State private var selection: PhotoSelection?
    @State private var sharingSelection = false
    @State private var choosingAlbum = false
    @State private var confirmingSelectionDelete = false

    /// The pills under the title (redesign, 2026-11-17). Videos and Favourites show their photos here.
    enum Tab: Hashable, CaseIterable {
        case library, albums, videos, favourites

        var title: String {
            switch self {
            case .library: "Months"
            case .albums: "Albums"
            case .videos: "Videos"
            case .favourites: "Favorites"
            }
        }

        var scope: PhotosModel.Scope? {
            switch self {
            case .library: .library
            case .albums: nil
            case .videos: .videos
            case .favourites: .favourites
            }
        }
    }

    /// The photo open full screen, and which photos the viewer moves through.
    struct Viewing: Equatable, Identifiable {
        var id: UUID { start }
        let scope: PhotosModel.Scope
        let start: UUID
    }

    /// `onOpenAccount` shows the account, where signing in and the recovery key live.
    public init(model: PhotosModel, onClose: (() -> Void)? = nil, onOpenAccount: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
        self.onOpenAccount = onOpenAccount
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack(path: $path) {
            // The header sits above the content, not over it, so one backdrop runs behind both without a seam (2026-12-02).
            VStack(spacing: 0) {
                header
                content
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Backdrop())
                .edgeSwipeBack(backAction, closesModule: !searching && tab != .albums)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let selection {
                        SelectionBar(
                            canShare: model.sender != nil || model.isSampleSelect, isEmpty: selection.count == 0,
                            onShare: { sharingSelection = true }, onAlbum: { choosingAlbum = true },
                            onDelete: { confirmingSelectionDelete = true }
                        )
                    }
                }
                .clearsBottomBar()
                .sheet(isPresented: $sharingSelection) { ShareSheet(model: model, items: chosen, albumName: nil) }
                .sheet(isPresented: $choosingAlbum) {
                    AlbumPickerSheet(model: model, items: chosen) { selection = nil }
                }
                .confirmationDialog(
                    chosen.count == 1 ? "Delete this photo?" : "Delete \(chosen.count) items?",
                    isPresented: $confirmingSelectionDelete, titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) {
                        let items = chosen
                        selection = nil
                        Task { await model.moveToRecentlyDeleted(items) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("They go to Recently deleted for \(PhotoLibrary.trashDays) days, on every device.")
                }
                .onChange(of: tab) { if tab == .albums { selection = nil } }
                // The app takes its bottom bar away while this is on.
                .onChange(of: selection != nil, initial: true) { _, on in model.isSelecting = on }
                #if os(iOS)
                // Photos draws its own header (redesign, 2026-11-17).
                .toolbar(.hidden, for: .navigationBar)
                #endif
                .navigationDestination(for: PhotosModel.Scope.self) { scope in
                    ScopeScreen(model: model, scope: scope, onBack: { if !path.isEmpty { path.removeLast() } }) { open($0, in: scope) } onAlbumDeleted: { path.removeAll() }
                        .clearsBottomBar()
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #else
                .navigationTitle("Photos")
                #endif
        }
        .tint(theme.accent.color)
        #if os(iOS)
        // A cover, so the app's floating bar is never over the photo.
        .fullScreenCover(item: $viewing) { viewer($0) }
        #else
        .overlay { if let viewing { viewer(viewing) } }
        #endif
        .onChange(of: picked) {
            let chosen = picked
            picked = []
            guard !chosen.isEmpty else { return }
            Task { await model.add(picks: chosen.map(PickedMedia.pick)) }
        }
        .alert("Photos", isPresented: noticeShown) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .sheet(isPresented: $choosingSource, onDismiss: openChosenSource) {
            AddPhotosSheet(hasCamera: hasCamera, hasGoogle: model.canImportFromGoogle || model.isSampleAdd) { chosenSource = $0 }
        }
        #if os(iOS)
        .alert("Camera access is off", isPresented: $cameraRefused) {
            Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $usingCamera) {
            CameraPicker(kinds: .photosAndVideos, longestVideo: VideoImport.maxDuration) { result in
                usingCamera = false
                guard let result else { return }
                let pick: PhotosModel.Pick = switch result {
                case .photo(let data): .photo { data }
                case .video(let url): .video { url }
                }
                Task { await model.add(picks: [pick]) }
            }
            .ignoresSafeArea()
        }
        #endif
        .photosPicker(isPresented: $showingPicker, selection: $picked, maxSelectionCount: PhotoSelection.limit, matching: .any(of: [.images, .videos, .livePhotos]), preferredItemEncoding: .current, photoLibrary: .shared())
        .task {
            await model.load()
            openRequested()
            #if DEBUG
            openDebugRoute()
            #endif
        }
        .sheet(isPresented: $showingGoogle) { GoogleImportSheet(model: model) }
        #if os(iOS)
        .sheet(isPresented: $showingSync) { SyncSheet(model: model) }
        #endif
        .onHomeShortcut(.addPhotos, ready: model.phase == .ready) { choosingSource = true }
        .onHomeShortcut(.albums, ready: model.phase == .ready) { tab = .albums }
        .onChange(of: model.requestedItem, initial: true) { openRequested() }
        .onChange(of: model.phase) { openRequested() }
        .onChange(of: model.requestedItem.flatMap { model.album($0)?.id }) { openRequested() }
        .onChange(of: model.requestedItem.map { id in model.items.contains { $0.id == id } }) { openRequested() }
    }

    #if DEBUG
    private func openDebugRoute() {
        let library = model.items(in: .library)
        switch model.debugRoute {
        case "select", "toalbum":
            var picked = PhotoSelection()
            for item in library.prefix(3) { picked.toggle(item.id) }
            selection = picked
            choosingAlbum = model.debugRoute == "toalbum"
        case "search":
            searching = true
            query = "snow"
        case "albums": tab = .albums
        case "album":
            tab = .albums
            if let album = model.albums.first { path = [.album(album.id)] }
        case "trash":
            tab = .albums
            path = [.recentlyDeleted]
        case "viewer": if let first = library.first(where: { $0.details.caption != nil }) ?? library.first { viewing = Viewing(scope: .library, start: first.id) }
        case "add": choosingSource = true
        #if os(iOS)
        case "sync": showingSync = true
        #endif
        default: break
        }
    }
    #endif

    /// A photo picked on the home tile opens in the viewer, over the library.
    private func openRequested() {
        guard model.phase == .ready, model.requestedItem != nil else { return }
        if let id = model.requestedItem, model.album(id) != nil {
            model.requestedItem = nil
            viewing = nil
            tab = .albums
            path = [.album(id)]
            return
        }
        // A partial cache must not consume a deep link before its row arrives.
        guard let requested = model.requestedItem, model.items.contains(where: { $0.id == requested }),
              let id = model.takeRequest() else { return }
        tab = .library
        path.removeAll()
        viewing = Viewing(scope: .library, start: id)
    }

    private func open(_ item: PhotoItem, in scope: PhotosModel.Scope) {
        withMotion(Motion.snappy) { viewing = Viewing(scope: scope, start: item.id) }
    }

    private func viewer(_ viewing: Viewing) -> some View {
        PhotoViewer(model: model, scope: viewing.scope, start: viewing.start, onSelect: viewing.scope == .recentlyDeleted ? nil : { id in
            var picked = PhotoSelection()
            picked.toggle(id)
            self.viewing = nil
            tab = .library
            path.removeAll()
            selection = picked
        }) {
            self.viewing = nil
        }
    }

    private var backAction: (() -> Void)? {
        if searching { return endSearch }
        if tab == .albums { return { tab = .library } }
        return onClose
    }

    private func endSearch() {
        searching = false
        searchFocused = false
        query = ""
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil && viewing == nil }, set: { if !$0 { model.notice = nil } })
    }

    /// What's picked, as it is now.
    private var chosen: [PhotoItem] {
        guard let selection else { return [] }
        let byID = Dictionary(model.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return selection.ids.compactMap { byID[$0] }.filter { $0.details.trashed == nil }
    }

    private func pick(_ item: PhotoItem) {
        if selection?.toggle(item.id) == false { model.notice = "Select up to \(PhotoSelection.limit) at a time." }
    }

    private func grid<Footer: View>(_ scope: PhotosModel.Scope, @ViewBuilder footer: @escaping () -> Footer) -> some View {
        PhotoGrid(
            model: model, scope: scope,
            onOpen: { selection == nil ? open($0, in: scope) : pick($0) },
            selection: selection, onStartSelecting: selection == nil ? { selection = PhotoSelection() } : nil,
            footer: footer
        )
    }

    private var isLibraryEmpty: Bool { model.items(in: .library).isEmpty }

    /// The front page's header, as Mail and Messages have it. Albums and Search are pages with their own.
    private var header: some View {
        let ready = model.phase == .ready
        return VStack(alignment: .leading, spacing: Metric.tileGap) {
            if let selection {
                ModuleHeader(selection.title, backTitle: "Cancel selecting", onBack: { self.selection = nil }) {
                    HeaderButton("Done", systemImage: "checkmark") { self.selection = nil }
                }
            } else if searching {
                PageBar(onBack: endSearch) { PageBarTitle("Search photos") } trailing: { EmptyView() }
            } else if tab == .albums, ready {
                ModuleHeader("Albums", backTitle: "Back", onBack: { tab = .library }) {
                    HeaderButton("New album", systemImage: "plus") { namingAlbum = true }
                }
            } else {
                HStack(spacing: Space.s2) {
                    Text("Photos").font(Typeface.display).lineLimit(1).minimumScaleFactor(0.45)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if ready {
                        HeaderButton("Add photos", systemImage: "plus") { choosingSource = true }
                            .disabled(model.isAdding)
                        moreMenu
                    } else if let onClose {
                        HeaderButton("Home", systemImage: "chevron.left", action: onClose)
                    }
                }
            }
            if (ready || model.phase == .loading) && selection == nil && (searching || tab != .albums) {
                if !isLibraryEmpty || model.phase == .loading {
                    SearchBox("Captions, places, things", text: $query)
                        .disabled(!ready)
                        .focused($searchFocused)
                        .onChange(of: searchFocused) { if searchFocused { searching = true } }
                }
                // Scrolls sideways rather than squashing the pills.
                if !searching { FilterPills(Tab.allCases, selection: $tab) { $0.title }.disabled(!ready) }
            }
            if ready { addingRow }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s1)
    }

    private var moreMenu: some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            #if os(iOS)
            if model.canSync {
                Button(model.isSyncing ? "Backing up this iPhone" : "Back up this iPhone",
                       systemImage: "arrow.triangle.2.circlepath") { showingSync = true }
            }
            #endif
            Button("Recently deleted", systemImage: "trash") { path.append(.recentlyDeleted) }
            Button("Bigger", systemImage: "plus.magnifyingglass") { model.change(columnsBy: -1) }
            Button("Smaller", systemImage: "minus.magnifyingglass") { model.change(columnsBy: 1) }
            AskTotalityMenuButton(context: AIAskContext(module: .photos))
        }
    }

    private var hasCamera: Bool {
        #if os(iOS)
        CameraPicker.isAvailable
        #else
        false
        #endif
    }

    private func openChosenSource() {
        defer { chosenSource = nil }
        switch chosenSource {
        case .iPhone: showingPicker = true
        case .google: showingGoogle = true
        case .camera:
            #if os(iOS)
            if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) {
                cameraRefused = true
            } else {
                usingCamera = true
            }
            #endif
        case nil: break
        }
    }

    /// While photos are adding: a way to stop.
    @ViewBuilder private var addingRow: some View {
        if model.isAdding {
            HStack(spacing: Space.s2) {
                ProgressView().accessibilityLabel("Adding photos")
                HeaderPill("Stop adding", systemImage: "stop.fill") { model.stopAdding() }
            }
        }
    }

    private var fixButton: (label: String, action: () -> Void)? {
        switch model.fix {
        case .openAccount:
            guard let onOpenAccount else { return nil }
            return ("Open your account", onOpenAccount)
        case .tryAgain:
            return ("Try again", { Task { await model.tryAgain() } })
        case nil:
            return nil
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            PageShape(.grid)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s4)
        case .unavailable(let title, let detail):
            let image = model.fix == .tryAgain ? "exclamationmark.triangle" : "lock.slash"
            ScrollView {
                if let fix = fixButton {
                    ProblemCard(title, systemImage: image, detail: detail) {
                        HeaderPill(fix.label, action: fix.action)
                    }
                } else {
                    ProblemCard(title, systemImage: image, detail: detail)
                }
            }
            .contentMargins(Space.s4, for: .scrollContent)
            .topScrollFade()
        case .ready where searching && selection == nil:
            // The viewer pages through the whole library, so a result opens among its neighbours.
            PhotoSearchResultsView(model: model, query: query, onOpen: { open($0, in: .library) }) { path.append(.album($0)) }
        case .ready where tab == .albums:
            AlbumsScreen(model: model, naming: $namingAlbum) { path.append($0) }
        case .ready where tab == .videos || tab == .favourites:
            let scope = tab.scope ?? .library
            if model.items(in: scope).isEmpty {
                PhotosMessage(
                    systemImage: tab == .videos ? "video" : "heart",
                    title: tab == .videos ? "No videos yet" : "No favorites yet"
                )
            } else {
                grid(scope) { EmptyView() }
            }
        case .ready where model.items(in: .library).isEmpty:
            EmptyCard(
                "No photos yet", systemImage: "photo.on.rectangle",
                detail: "Photos and videos are sealed here before they upload, so only your devices can see them."
            ) {
                HeaderPill("Add photos", systemImage: "plus") { choosingSource = true }
                    .disabled(model.isAdding)
            }
            .padding(.horizontal, Space.s4)
        case .ready:
            grid(.library) { LibraryFooter(model: model) }
        }
    }
}

/// Photos in months, newest first. Pinch to see more or fewer in a row.
struct PhotoGrid<Footer: View>: View {
    let model: PhotosModel
    let scope: PhotosModel.Scope
    let onOpen: (PhotoItem) -> Void
    var selection: PhotoSelection? = nil
    /// Shows Select beside the newest month.
    var onStartSelecting: (() -> Void)? = nil
    @ViewBuilder let footer: () -> Footer
    @State private var pinch: CGFloat = 1

    var body: some View {
        let theme = Theme.current
        let gap = Space.s1
        let columns = Array(repeating: GridItem(.flexible(), spacing: gap), count: model.columns)
        // An album is one plain grid under its name.
        let showsMonths = if case .album = scope { false } else { true }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s3, pinnedViews: [.sectionHeaders]) {
                ForEach(model.months(in: scope)) { month in
                    Section {
                        LazyVGrid(columns: columns, spacing: gap) {
                            ForEach(month.items) { item in
                                Button { onOpen(item) } label: {
                                    PhotoCell(model: model, item: item, showsDaysLeft: scope == .recentlyDeleted)
                                        .clipShape(RoundedRectangle(cornerRadius: Space.s1, style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            if selection?.contains(item.id) == true {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(Typeface.title)
                                                    .foregroundStyle(theme.accentOn.color, theme.accent.color)
                                                    .padding(Space.s1)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selection?.contains(item.id) == true ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, Space.s4)
                    } header: {
                        if showsMonths {
                            monthHeader(month, selects: month.id == model.months(in: scope).first?.id)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.horizontal, Space.s4)
                            .padding(.vertical, Space.s2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Backdrop())
                        }
                    }
                }
                footer()
            }
            .padding(.bottom, Space.s5)
        }
        .scaleEffect(pinch, anchor: .center)
        .gesture(
            MagnifyGesture()
                .onChanged { pinch = min(max($0.magnification, 0.85), 1.15) }
                .onEnded { value in
                    withMotion(Motion.snappy) {
                        pinch = 1
                        if value.magnification > 1.15 { model.change(columnsBy: -1) }
                        if value.magnification < 0.85 { model.change(columnsBy: 1) }
                    }
                }
        )
        .pullsToRefresh(with: model.refresher)
        .accessibilityAction(named: "Bigger photos") { model.change(columnsBy: -1) }
        .accessibilityAction(named: "Smaller photos") { model.change(columnsBy: 1) }
    }

    /// The month, with Select beside the newest. At large text Select drops below and the month wraps by word.
    private func monthHeader(_ month: PhotosModel.Month, selects: Bool) -> some View {
        let title = Text(month.title).accessibilityAddTraits(.isHeader)
        let select = Group {
            if selects, let onStartSelecting {
                Button("Select", action: onStartSelecting)
                    .buttonStyle(TextPress())
                    .foregroundStyle(Theme.current.textPrimary.color)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack {
                title.lineLimit(1).fixedSize()
                Spacer(minLength: Space.s2)
                select.fixedSize()
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                title.fixedSize(horizontal: false, vertical: true)
                select
            }
        }
    }
}

/// The bottom of the library: what's waiting, what can't open, the space used, and what the server sees.
struct LibraryFooter: View {
    let model: PhotosModel

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s1) {
            if let waiting = model.waitingLine {
                Text(waiting).foregroundStyle(model.isFull ? theme.danger.color : theme.textSecondary.color)
            }
            if model.unreadable > 0 {
                Text((model.unreadable == 1
                    ? "One photo can't be opened with this device's key."
                    : "\(model.unreadable) photos can't be opened with this device's key.")
                    + " Check in your account that this device has joined your recovery key.")
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let sync = model.syncLine {
                Text(sync).foregroundStyle(model.syncReport?.full == true ? theme.danger.color : theme.textSecondary.color)
            }
            if let usage = model.usageLine {
                Text(usage).foregroundStyle(theme.textSecondary.color)
            }
            Text("End-to-end encrypted. The server sees how many photos and albums you have, their sizes, and when they were added.")
                .foregroundStyle(theme.textTertiary.color)
        }
        .font(Typeface.caption)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s5)
    }
}

/// One square in the grid, filled from the sealed thumbnail once it's opened.
/// Square in a grid, or whatever frame it's given on the home tile.
private struct CellShape: ViewModifier {
    let fills: Bool

    func body(content: Content) -> some View {
        if fills {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content.aspectRatio(1, contentMode: .fit)
        }
    }
}

struct PhotoCell: View {
    let model: PhotosModel
    let item: PhotoItem
    var showsDaysLeft = false
    /// Fills whatever frame it's given, as on the home tile, rather than keeping square.
    var fills = false
    @State private var loaded: (id: UUID, image: CGImage)?

    var body: some View {
        let theme = Theme.current
        Color.clear
            .modifier(CellShape(fills: fills))
            .overlay {
                FadingPicture(loaded?.id == item.id ? loaded?.image : model.cachedThumbnail(item), blur: item.details.blur) { image in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    WaitingPhotoCell().id(item.id)
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if item.details.favourite {
                    Image(systemName: "heart.fill")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.accent.color)
                        .padding(Space.s1)
                        .background(theme.surface.color.opacity(0.85), in: Circle())
                        .padding(Space.s1)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                if showsDaysLeft, let days = PhotosModel.daysLeft(item) {
                    Text(days == 1 ? "1 day" : "\(days) days")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s2)
                        .background(theme.surface.color.opacity(0.85), in: Capsule())
                        .padding(Space.s1)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                if item.details.isLive {
                    Image(systemName: "livephoto")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(Space.s1)
                        .background(theme.surface.color.opacity(0.85), in: Circle())
                        .padding(Space.s1)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.details.isVideo, let duration = item.details.duration {
                    Text(PhotosModel.durationText(duration))
                        .font(Typeface.micro)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s2)
                        .background(theme.surface.color.opacity(0.85), in: Capsule())
                        .padding(Space.s1)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.isWaiting {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.accent.color, theme.surface.color)
                        .padding(Space.s1)
                        .accessibilityHidden(true)
                }
            }
            // Badges stay small enough to leave the picture showing at the largest text sizes.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(label)
            .task(id: item.id) {
                if let image = await model.thumbnail(item), !Task.isCancelled { loaded = (item.id, image) }
            }
    }

    private var label: String {
        Self.label(of: item, showsDaysLeft: showsDaysLeft)
    }

    static func label(of item: PhotoItem, showsDaysLeft: Bool = false) -> String {
        let kind = item.details.isVideo ? "Video" : item.details.isLive ? "Live Photo" : "Photo"
        var parts = ["\(kind) from \(item.date.formatted(date: .long, time: .shortened))"]
        if item.details.isVideo, let duration = item.details.duration { parts.append(PhotosModel.durationText(duration)) }
        if item.details.favourite { parts.append("favorite") }
        if let caption = item.details.caption { parts.append(caption) }
        if item.isWaiting { parts.append("waiting to upload") }
        if showsDaysLeft, let days = PhotosModel.daysLeft(item) { parts.append(days == 1 ? "deleted for good in 1 day" : "deleted for good in \(days) days") }
        return parts.joined(separator: ", ")
    }
}

/// An empty state for a photo grid.
struct PhotosMessage: View {
    let systemImage: String
    let title: String
    var detail: String? = nil

    var body: some View {
        EmptyCard(title, systemImage: systemImage, detail: detail)
            .padding(.horizontal, Space.s4)
    }
}

/// Old records may have neither a blur nor a decoded thumbnail.
private struct WaitingPhotoCell: View {
    @State private var visible = false

    var body: some View {
        Theme.current.surfaceSunken.color.opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for: Motion.shapeWait)
                if !Task.isCancelled { visible = true }
            }
    }
}
