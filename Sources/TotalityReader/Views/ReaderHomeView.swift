import SwiftUI
import TotalityUI

enum ReaderRoute: Hashable {
    case folder(UUID)
    case item(ReaderItem)
    case trash
    /// Search, over the library or one folder.
    case find(UUID?)
    /// A folder in Google Drive (issue 102).
    case drive(DriveLocation)
    /// A file in Google Drive, opened in the Reader's viewers.
    case driveFile(DriveFileRoute)
    /// The journal (issue 128), opened at today, or at a day a search found.
    case journal(String?)
    /// Docs shared with other Totality users (issue 228), and one of them by its room.
    case shared
    case sharedDoc(String)

    var opens: UUID? {
        switch self {
        case .folder(let id): id
        case .item(let item): item.id
        case .trash, .find, .drive, .driveFile, .journal, .shared, .sharedDoc: nil
        }
    }

    var readingItemID: UUID? {
        switch self {
        case .item(let item) where item.kind != .journal: item.id
        default: nil
        }
    }
}

/// The Reader's front door: the top of the library, and everything that outlives one screen.
public struct ReaderHomeView: View {
    @Bindable private var model: ReaderModel
    private let showsPlaybackControls: Bool
    private let onClose: (() -> Void)?
    @State private var path: [ReaderRoute] = []

    public init(model: ReaderModel, showsPlaybackControls: Bool = true, onClose: (() -> Void)? = nil) {
        self.model = model
        self.showsPlaybackControls = showsPlaybackControls
        self.onClose = onClose
    }

    @ViewBuilder private var playbackControls: some View {
        if model.listen.isPreparing {
            ProgressView("Preparing audio")
        } else if let current = model.listen.current {
            Button {
                model.showsListenPlayer = true
            } label: {
                Label(current.title, systemImage: "headphones")
                    .font(Typeface.callout)
                    .lineLimit(1)
                    .padding(.horizontal, Space.s4)
                    .frame(minHeight: Metric.headerButton)
                    .neumorphic(.raised, in: Capsule())
            }
            .buttonStyle(SoftPress())
            .accessibilityHint("Opens the player")
            .modifier(ListenQueueGesture(listen: model.listen))
        }
    }

    @State private var showingUpNext = false

    private var player: some View {
        VStack(spacing: Space.s4) {
            PageBar(onBack: { model.showsListenPlayer = false }) { EmptyView() } trailing: {
                HeaderButton("Up next", systemImage: "list.bullet") { showingUpNext = true }
            }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                if let current = model.listen.current {
                    Button {
                        model.showsListenPlayer = false
                        if current.source == nil, model.visibleReadingID(routeReadingID: path.last?.readingItemID) != current.id {
                            model.requestedItem = current.id
                        }
                    } label: {
                        let item = model.items.first { $0.id == current.id }
                        VStack(spacing: Space.s4) {
                            ReaderBookArt(id: current.id, title: current.title, item: item, model: model)
                                .frame(width: 150, height: 216)
                            Text(model.listeningChapter(for: current) ?? current.title).font(Typeface.title)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.current.textPrimary.color)
                }
                ListenBar(listen: model.listen, timer: model.playerTimer, isFull: true) {
                    Task { await model.readHeadingsChanged() }
                }
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .simultaneousGesture(DragGesture(minimumDistance: Space.s6).onEnded { drag in
            if Self.opensUpNext(drag.translation) { showingUpNext = true }
        })
        .sheet(isPresented: $showingUpNext) { UpNextSheet(listen: model.listen) }
    }

    /// One swipe up, more up than sideways.
    nonisolated static func opensUpNext(_ translation: CGSize) -> Bool {
        translation.height < -Space.s7 && -translation.height > abs(translation.width)
    }

    public var body: some View {
        #if DEBUG
        if let route = model.debugBookRoute {
            BookSample(route: route, model: model).id(route).clearsBottomBar()
        } else { libraryBody }
        #else
        libraryBody
        #endif
    }

    private var libraryBody: some View {
        // Stacked, not a safe area inset: an inset never reaches a pushed page, so the end of a document
        // stayed behind the bar.
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                ReaderFolderView(folder: nil, model: model, path: $path)
                    .edgeSwipeBack(onClose)
                    .clearsBottomBar()
                    .navigationDestination(for: ReaderRoute.self) { route in
                        Group {
                            switch route {
                            case .folder(let id):
                                ReaderFolderView(folder: id, model: model, path: $path)
                            case .item(let item) where item.kind == .journal:
                                JournalView(model: model, showing: item.journal?.about ?? item.journal?.day)
                            case .item(let item):
                                ReaderItemView(item: item, model: model)
                            case .journal(let day):
                                JournalView(model: model, showing: day)
                            case .trash:
                                ReaderTrashView(model: model)
                            case .find(let scope):
                                ReaderFindView(scope: scope, model: model, path: $path)
                            case .drive(let location):
                                if let drive = model.drive {
                                    DriveFolderView(location: location, drive: drive)
                                }
                            case .driveFile(let file):
                                DriveFileView(route: file, model: model)
                            case .shared:
                                if let shared = model.shared { SharedDocsView(shared: shared) }
                            case .sharedDoc(let room):
                                if let shared = model.shared { SharedDocScreen(room: room, model: model, shared: shared) }
                            }
                        }
                        .clearsBottomBar()
                    }
            }
            // With its own player below the pages, they already stop above the bar.
            .transformEnvironment(\.bottomBarInset) { height in
                if showsPlaybackControls, model.showsFloatingPlaybackBar(routeOpens: path.last?.readingItemID) { height = 0 }
            }
            .tint(Theme.current.accent.color)
            if showsPlaybackControls, model.showsFloatingPlaybackBar(routeOpens: path.last?.readingItemID) {
                playbackControls
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
            }
        }
        // One backdrop under the pages and the player, so the player floats as glass rather than sitting
        // in a strip of its own (canvas, 2026-12-03).
        .background(Backdrop())
        #if os(iOS)
        .fullScreenCover(isPresented: $model.showsListenPlayer) { player }
        #else
        .sheet(isPresented: $model.showsListenPlayer) { player }
        #endif
        .onChange(of: model.listen.isActive) {
            if !model.listen.isActive { model.showsListenPlayer = false }
        }
        .onChange(of: model.listen.sentence) { model.playerTimer.observePlayback(listen: model.listen) }
        .onChange(of: model.listen.current?.id) { model.playerTimer.observePlayback(listen: model.listen) }
        .alert("Reader", isPresented: noticeShown) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .task {
            // Loading the voice takes seconds, so it starts when the Reader opens, not when Listen is pressed.
            ListenPreferences.applySavedSpeed(to: model.listen)
            // One writing page is kept ready, so a doc can be typed in sooner.
            // A moment later, so a doc being opened at once isn't made to share the work.
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await WritingPagePool.shared.warm()
            }
            model.listen.warmUp()
            await model.load()
        }
        .onDisappear { model.goBack = nil }
        .onChange(of: path) {
            if !path.contains(where: { if case .find = $0 { true } else { false } }) { model.query = "" }
            if path.isEmpty, let back = model.goBack {
                model.goBack = nil
                back()
            }
            guard let id = path.last?.opens else { return }
            Task { await model.markOpened(id) }
        }
        .task(id: model.shared?.requestedLinkedRoom) {
            guard let room = model.shared?.requestedLinkedRoom else { return }
            model.shared?.requestedLinkedRoom = nil
            path = [.sharedDoc(room)]
        }
        .sheet(item: Binding(
            get: { model.requestedConflict.flatMap { id in model.conflictCopies.first { $0.id == id } } },
            set: { if $0 == nil { model.requestedConflict = nil } }
        )) { copy in
            ConflictReviewSheet(model: model, copy: copy) { model.requestedConflict = nil }
        }
        .task(id: "\(model.requestedItem?.uuidString ?? "")-\(model.library.items.map { "\($0.id):\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: ","))") {
            guard let id = model.requestedItem else { return }
            // A linked Drive folder, or a file opened from one, on the home tile.
            if let route = await model.openDriveShelfEntry(id) {
                guard !Task.isCancelled, model.requestedItem == id else { return }
                if let route {
                    model.requestedItem = nil
                    path = [route]
                } else {
                    // Retain pending if Drive isn't cached yet rather than declaring gone on first miss.
                    model.listenWhenOpened = false
                }
                return
            }
            let item = try? await model.currentItem(id)
            guard !Task.isCancelled, model.requestedItem == id else { return }
            if let item {
                model.requestedItem = nil
                if item.kind == .journal, let day = item.journal?.about ?? item.journal?.day {
                    let journalOnTop: Bool = switch path.last {
                    case .journal: true
                    case .item(let current) where current.kind == .journal: true
                    default: false
                    }
                    if journalOnTop {
                        model.requestedJournalDay = day
                    } else {
                        path = [.item(item)]
                    }
                } else {
                    path = [.item(item)]
                }
            } else {
                // Keep pending across cache misses so refreshed library data retries automatically (#5).
                model.listenWhenOpened = false
            }
        }
        .task(id: model.requestedDriveHit) {
            guard let hit = model.requestedDriveHit else { return }
            let route = await model.openDriveSearchHit(hit)
            guard !Task.isCancelled, model.requestedDriveHit == hit else { return }
            if let route {
                path = [route]
            } else {
                model.notice = DriveProblem.notFound.message
            }
            model.requestedDriveHit = nil
        }
        .task(id: model.linkedItem) {
            guard let id = model.linkedItem else { return }
            let item = try? await model.currentItem(id)
            guard !Task.isCancelled, model.linkedItem == id else { return }
            if let item {
                path.append(.item(item))
            } else {
                model.notice = ReaderError.notFound.message
            }
            model.linkedItem = nil
        }
        .task(id: model.query) {
            try? await Task.sleep(for: Motion.typingPause)
            guard !Task.isCancelled else { return }
            await model.search()
        }
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }
}

extension ReaderItem {
    var systemImage: String {
        switch typeName {
        case "Folder": "folder"
        case "Doc": "doc.text"
        case "PDF": "doc.richtext"
        case "EPUB": "book.closed"
        case "Word": "doc.plaintext"
        case "Article": "newspaper"
        case "Journal": "text.book.closed"
        default: "doc"
        }
    }

    /// The quiet line under a name.
    var detail: String {
        detail(on: updatedAt)
    }

    func detail(on date: Date) -> String {
        let date = date.formatted(date: .abbreviated, time: .omitted)
        return kind == .note ? date : "\(typeName) · \(date)"
    }
}

struct ReaderRow: View {
    let item: ReaderItem
    let snippet: String?
    var location: String? = nil
    var model: ReaderModel? = nil
    /// Adds how many marks a PDF has to its line.
    var countsMarks = false
    var isDrive = false

    @State private var marks = 0

    private var line: String {
        let base = snippet ?? item.detail
        guard countsMarks, marks > 0, base.hasPrefix("PDF"), model?.sampleDetail(of: item.id) == nil else { return base }
        return "\(base) · \(marks == 1 ? "1 mark" : "\(marks) marks")"
    }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            ReaderRowIcon(item: item, model: model, isDrive: isDrive)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(item.displayTitle)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                Text(line)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
                if let location {
                    Text(location)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .task(id: item.id) {
            guard countsMarks, item.mime == "application/pdf", let model else { return }
            marks = await model.markCount(of: item.id)
        }
    }
}

/// Displays a local cover, or a stable color and icon while it loads and when none is available.
struct ReaderCover: View {
    let systemImage: String
    let isAccent: Bool
    var width: CGFloat = Space.s6 + Space.s3
    var height: CGFloat = Space.s7 + Space.s2
    var toneID: UUID? = nil
    var item: ReaderItem? = nil
    var model: ReaderModel? = nil

    @State private var thumbnail: CGImage?
    @State private var loadedID: UUID?

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        Group {
            if let thumbnail, loadedID == item?.id {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: fills(thumbnail) ? .fill : .fit)
            } else {
                Image(systemName: systemImage)
                    .font(Typeface.headline)
                    .foregroundStyle(toneID != nil ? Theme.light.accentOn.color : (isAccent ? theme.accentOn.color : theme.accent.color))
            }
        }
        .frame(width: width, height: height)
        .background(toneID.map { CoverTone.tone(for: $0.uuidString).color }
                    ?? (isAccent ? theme.accent.color : theme.highlight.color), in: shape)
        .clipShape(shape)
        .accessibilityHidden(true)
        .task(id: item?.id) {
            guard let model, let item, item.isBook else { return }
            let image = await CoverThumbnails.shared.image(for: item, in: model.vault) { [weak model] in
                await model?.drive?.keptCopy(forShelf: item.id)
            }
            guard !Task.isCancelled else { return }
            thumbnail = image
            loadedID = item.id
        }
    }

    /// A page nearly the cover's own shape fills it, so no strip of colour shows along two edges. A real cover
    /// of another shape is shown whole.
    private func fills(_ image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0, width > 0, height > 0 else { return false }
        let ratio = (CGFloat(image.width) / CGFloat(image.height)) / (width / height)
        return min(ratio, 1 / ratio) > 0.93
    }
}

struct ReaderMessage: View {
    let systemImage: String
    let title: String
    var detail: String? = nil
    var retry: (() -> Void)?

    var body: some View {
        // The glass canvas's empty board (2026-12-02).
        Group {
            if let retry {
                EmptyCard(title, systemImage: systemImage, detail: detail) {
                    HeaderPill("Try again", isProminent: true, action: retry)
                }
            } else {
                EmptyCard(title, systemImage: systemImage, detail: detail)
            }
        }
        .statePage()
    }
}

/// A big file being sealed into the Reader, a piece at a time.
struct ImportBar: View {
    let progress: ImportProgress

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text("Adding \(progress.name)")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
            // A flat track, never set into the page (issue 132).
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.surface.color)
                    Capsule().fill(theme.accent.color)
                        .frame(width: geometry.size.width * min(1, max(0, progress.fraction)))
                }
            }
            .frame(height: Space.s1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Adding \(progress.name), \(Int(progress.fraction * 100)) percent")
    }
}
