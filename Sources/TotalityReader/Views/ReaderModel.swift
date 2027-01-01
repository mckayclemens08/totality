import CoreGraphics
import Foundation
import Observation
import os
import TotalityCore

/// What the Reader screens show. All work happens in the vault.
@MainActor
@Observable
public final class ReaderModel {
    public enum Phase: Equatable {
        case loading, ready, failed
    }

    private static let glanceTitles = 5
    private static let playbackTiming = OSSignposter(subsystem: "app.totality", category: "Playback")

    public private(set) var alertRevision = 0
    public internal(set) var phase = Phase.loading {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var library = ReaderLibrary() {
        didSet { if library != oldValue { alertRevision += 1 } }
    }
    public private(set) var trash: [TrashedItem] = []
    public private(set) var unreadable = 0
    public internal(set) var libraryRefreshFailed = false
    public internal(set) var showingSavedCopy = false
    private var coverCopy: ReaderHomeCover?
    private var coverImage: CGImage?

    public var homeCoverCopy: ReaderHomeCover? {
        guard let coverCopy, coverCopy.matches(frontOfShelf?.coverItem),
              !deletedItemIDs.contains(coverCopy.id), !closed else { return nil }
        return coverCopy
    }

    func homeCover(for entry: ShelfEntry) -> CGImage? {
        guard let copy = homeCoverCopy, copy.matches(entry.coverItem) else { return nil }
        return coverImage
    }

    func rememberHomeCover(_ image: CGImage, for item: ReaderItem) async {
        guard let copy = await CoverThumbnails.shared.homeCopy(image, item: item),
              !Task.isCancelled, !closed, copy.matches(frontOfShelf?.coverItem) else { return }
        coverImage = image
        coverCopy = copy
    }

    public private(set) var deletedItemIDs: Set<UUID> = [] {
        didSet { if deletedItemIDs != oldValue { alertRevision += 1 } }
    }
    public private(set) var hits: [ReaderSearchHit] = []
    public var query = ""
    /// What was last looked for. Kept only while the app runs, so nothing typed is written down.
    var recentSearches: [String] = []
    /// The last thing deleted, while Undo is offered.
    var recentlyDeleted: ReaderItem?
    /// Everything one Delete took, so one Undo brings it all back.
    private(set) var recentlyDeletedBatch: [ReaderItem] = []
    #if DEBUG
    var journalSample: JournalSample?
    public static let journalRoutes: Set<String> = ["journal", "m-jrn", "jmonth", "jday", "jsearch"]
    var debugBookRoute: String?
    var debugBookState = "sample"
    public static let bookRoutes: Set<String> = ["book", "m-book", "toc", "text", "listen", "m-speed", "m-sleep", "voices", "lqueue"]
    var debugRoute: String?
    #if DEBUG
    /// The invented PDF the marking routes open. It's only ever in memory.
    var debugPDF: DebugPDF?
    var debugPDFRoute: String?
    var sampleWriting = false
    private var sampleWritingMarks: ReaderMarks?
    #endif
    #endif
    /// Goes back to where an item was opened from, such as a chat, once the item closes.
    @ObservationIgnored public var goBack: (() -> Void)?
    /// An item another module asked to open. The home screen takes it from here.
    public var requestedItem: UUID? {
        didSet {
            guard requestedItem != nil else { return }
            requestedDriveHit = nil
            linkedItem = nil
            linkedHeading = nil
        }
    }
    /// A conflict copy the Outbox asked to review. The home screen shows its choice sheet.
    public var requestedConflict: UUID?
    /// Set with `requestedItem` when the home tile's Listen needs the item open first, as a Drive file
    /// does. The item's page starts Listen when it opens and clears this.
    public var listenWhenOpened = false
    /// A Drive file home search found, by its result's ID. The home screen takes it from here.
    public var requestedDriveHit: String? {
        didSet {
            guard requestedDriveHit != nil else { return }
            requestedItem = nil
            linkedItem = nil
            linkedHeading = nil
            listenWhenOpened = false
        }
    }
    /// A doc a wiki link leads to. It opens on top of the doc the link is in, so Back returns there.
    public var linkedItem: UUID? {
        didSet {
            guard linkedItem != nil else { return }
            requestedItem = nil
            requestedDriveHit = nil
            listenWhenOpened = false
        }
    }
    /// A heading a wiki link named, for the doc it leads to to jump to once it opens.
    public var linkedHeading: LinkedHeading?
    /// True once this device syncs, which decides what the screen can truthfully say about recovery.
    public var isSynced = false
    /// A problem to show the person, cleared when they dismiss it.
    public var notice: String?
    /// Makes tasks from what's read, through the registry (issue 123, step 4). Nil hides Add to Tasks.
    @ObservationIgnored public var taskMaker: (any TaskMaker)?
    /// A task waiting for its title in the Add to Tasks sheet.
    public var taskDraft: TaskDraft?
    /// A big file being imported, and how far it's got, for the progress bar.
    public private(set) var importing: ImportProgress?
    /// Where imports show once the folder they're going into is left.
    @ObservationIgnored var jobs = ProgressJobs.shared
    @ObservationIgnored var importingFiles = Set<URL>()
    /// The journal (issue 128): every day with writing, and the notes added under them.
    public internal(set) var journal = JournalListing.empty
    /// Nil until the journal has been read, and false when it couldn't be.
    public internal(set) var journalLoaded: Bool?
    /// Words in today's entry, for the journal's row.
    public internal(set) var journalTodayWords = 0
    @ObservationIgnored public var clearJournalSearchResults: (() -> Void)?
    var journalInHome = false
    var journalDrafts: [UUID: JournalDraft] = [:]
    var journalAction: JournalAction?
    /// How much room is left in the account's storage on the Totality server, or nil when it can't be
    /// told right now. The app sets it, so a file that won't fit is refused before it's sealed.
    public var storageLeft: (@Sendable () async -> Int?)?
    /// Files opened from a group's Docs, which aren't this person's own.
    var borrowed: Set<UUID> = []

    public let listen: ListenController
    /// Linked Google Drive folders (issue 102), or nil when this build has no Google sign-in.
    public var drive: DriveModel? {
        didSet {
            oldValue?.shelfChanged = nil
            drive?.shelfChanged = { [weak self] in self?.alertRevision += 1 }
            if (oldValue?.recent ?? []) != (drive?.recent ?? []) { alertRevision += 1 }
        }
    }
    /// Where the person stopped in each file, synced as one sealed record (issue 117).
    public var places: ReadingPlaceBook?

    /// Words picked for Ask, each waiting for the one question it was picked for.
    @ObservationIgnored private var passages: [String: (item: UUID, text: String)] = [:]
    private static let passagePrefix = "passage:"

    /// Holds picked words for one Ask. The id names that Ask alone, so nothing else can read them, and a
    /// question carrying it can't be mistaken for one about the whole file.
    public func keepPassage(_ words: String, of item: ReaderItem) -> String {
        let id = Self.passagePrefix + UUID().uuidString
        passages[id] = (item.id, "From “\(item.displayTitle)”\n" + words.prefix(6000))
        return id
    }

    public static func isPassage(_ id: String) -> Bool { id.hasPrefix(passagePrefix) }

    /// The words and the item they're from, once. After that there's nothing to read, never the whole file.
    public func takePassage(_ id: String) -> (item: UUID, text: String)? {
        passages.removeValue(forKey: id)
    }

    func marks(of item: UUID) async -> [ReaderMarks.Version] {
        #if DEBUG
        // Only for `-show reader -at doc-marks`: the mockup's doc has none.
        if sampleWriting, item == Self.writingSampleID {
            if sampleWritingMarks == nil {
                var marks = ReaderMarks(item: item)
                if ProcessInfo.processInfo.arguments.contains("doc-marks") {
                    for version in Self.writingSampleMarks() { marks.add(version.mark, as: version.revision) }
                }
                sampleWritingMarks = marks
            }
            return sampleWritingMarks?.shown ?? []
        }
        if let sample = debugPDF, sample.item.id == item { return sample.marks.shown }
        #endif
        return (try? await places?.marks(of: item))?.shown ?? []
    }

    private var makingMarkedCopy = false
    private(set) var oversizedCopies: Set<UUID> = []

    /// A new PDF of a file with its marks, or nil after saying why not.
    func markedCopy(of item: ReaderItem) async -> MarkedCopy? {
        guard !makingMarkedCopy else { return nil }
        makingMarkedCopy = true
        defer { makingMarkedCopy = false }
        do {
            var kept = try await places?.marks(of: item.id)
            #if DEBUG
            if let sample = debugPDF, sample.item.id == item.id { kept = sample.marks }
            #endif
            guard let kept, !kept.shown.isEmpty else {
                notice = "There are no marks to save yet."
                return nil
            }
            let data: Data?
            if item.mime == "application/pdf" {
                let original = try await file(of: item.id)
                if original.count > ReaderFile.wholeLimit {
                    let budget = MarkedCopy.outputBudget
                    guard original.count <= budget else {
                        notice = MarkedCopy.title(tooLarge: true)
                        return nil
                    }
                    guard let pdf = LargePDF(original) else { throw ReaderError.notReadable }
                    let password = kept.password ?? original.password
                    if pdf.isLocked, let password { _ = pdf.unlock(password) }
                    data = await MarkedCopyMaker.largePDF(pdf, marks: kept.shown, password: password, budget: budget) {
                        oversizedCopies.insert(item.id)
                        notice = MarkedCopy.title(tooLarge: true)
                    }
                    if oversizedCopies.contains(item.id) { return nil }
                } else {
                    data = MarkedCopyMaker.pdf(try ReadableText.whole(original), marks: kept.shown, password: kept.password)
                }
            } else {
                data = MarkedCopyMaker.pdf(reading: try await document(of: item.id).plainText, marks: kept.shown)
            }
            if let data { return MarkedCopy(data: data, title: item.displayTitle) }
        } catch {}
        notice = "A copy with marks couldn’t be made."
        return nil
    }

    /// Returns the marks to show, or says it couldn't and leaves what's kept as it was.
    func changeMarks(of item: UUID, _ change: @Sendable (inout ReaderMarks) -> Void) async -> [ReaderMarks.Version]? {
        #if DEBUG
        if sampleWriting, item == Self.writingSampleID {
            _ = await marks(of: item)
            guard var marks = sampleWritingMarks else { return nil }
            change(&marks)
            sampleWritingMarks = marks
            return marks.shown
        }
        if var sample = debugPDF, sample.item.id == item {
            change(&sample.marks)
            debugPDF = sample
            return sample.marks.shown
        }
        #endif
        do {
            guard let places else { return nil }
            return try await places.changeMarks(of: item, change).shown
        } catch {
            notice = "That mark couldn’t be saved. Try again."
            return nil
        }
    }

    /// Unlocks with the password kept with this file, if there is one.
    func unlock(_ pdf: PDFSource, item: UUID) async -> Bool {
        guard let password = (try? await places?.marks(of: item))?.password, pdf.unlock(password) else { return false }
        await vault.keepOpen(password, for: item)
        return true
    }

    /// Keeps a password only once it has opened the file.
    func unlock(_ pdf: PDFSource, item: UUID, typed password: String) async -> Bool {
        guard pdf.unlock(password) else { return false }
        #if DEBUG
        if item == debugPDF?.item.id { return true }
        #endif
        _ = try? await places?.changeMarks(of: item) { $0.keep(password: password) }
        await vault.keepOpen(password, for: item)
        return true
    }
    /// Docs shared with other Totality users (issue 228), or nil where Messages' rooms aren't linked.
    public var shared: SharedDocsModel? {
        didSet {
            oldValue?.roomsChanged = nil
            shared?.roomsChanged = { [weak self] in self?.alertRevision += 1 }
            if (oldValue?.docs.map(\.room) ?? []) != (shared?.docs.map(\.room) ?? []) { alertRevision += 1 }
        }
    }
    /// Where the Reader notes which private doc each shared room came from. Tests use their own.
    @ObservationIgnored public var sharedFrom = UserDefaults.standard
    /// The signed-in account's own settings, for its writing goal and count.
    @ObservationIgnored public var goalDefaults = UserDefaults.standard
    /// Where the person is in the front item, for the home square, such as "Page 112".
    public internal(set) var homePlace: String?
    var homePlaceID: UUID?
    var homeReadingFraction: Double?
    #if DEBUG
    var isHomeSample = false
    #if DEBUG
    /// The words under a sample row, where the mockup shows more than the sample really holds.
    var sampleDetails: [UUID: String] = [:]
    var sampleDriveIDs: Set<UUID> = []
    #endif
    #endif
    /// The journal's code, in its own file, reaches the vault too.
    let vault: ReaderVault
    /// The latest item's text and its sentences, made ahead so Listen starts sooner.
    private var prepared: (id: UUID, readHeadings: Bool, split: Task<Result<(String, ListenScript), any Error>, Never>)?

    public init(vault: ReaderVault, listen: ListenController) {
        self.vault = vault
        self.listen = listen
        listen.onPosition = { [vault] id, offset in
            Task { try? await vault.setListenPosition(offset, of: id) }
        }
        refresher.add("device") { [weak self] in
            await self?.load()
            return .done
        }
    }

    /// Brings the library up to date. The app adds the step that syncs with the person's other devices.
    public let refresher = Refresher()

    public var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var items: [ReaderItem] {
        library.items
    }

    /// For the home tile: what's playing, then what was opened last, from the library or Google Drive.
    /// Nil until the library opens, so a tile can't claim it's empty while it's loading.
    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        let shelf = shelf
        guard !shelf.isEmpty else { return ModuleGlance(lines: ["Nothing saved yet"], isQuiet: true) }
        let playing = glanceTrack
        let recent = glanceTitles(in: shelf, leaving: playing?.id).map(\.title)
        let count = switch items.count {
        case 0: "In Google Drive"
        case 1: "1 item"
        default: "\(items.count) items"
        }
        let frontRef: ContentRef? = frontOfShelf.flatMap { entry in
            switch entry {
            case .item(let item):
                return ContentRef(
                    module: .reader,
                    kind: item.kind == .note ? .note : .file,
                    id: item.id,
                    keyRef: .crk(objectID: item.id),
                    preview: ContentRef.Preview(title: item.displayTitle)
                )
            default:
                return nil
            }
        }
        let hero: GlanceHero? = frontOfShelf.map { entry in
            GlanceHero(
                itemID: entry.id,
                title: entry.title,
                detail: homePlaceID == entry.id ? homePlace : nil,
                progress: homePlaceID == entry.id ? homeReadingFraction : nil
            )
        }
        return ModuleGlance(
            lines: (playing.map { ["Listening to \($0.title)"] } ?? []) + recent + [count],
            reference: frontRef,
            hero: hero
        )
    }

    private var glanceTrack: ListenTrack? {
        guard let track = listen.current, track.source == nil else { return nil }
        return track
    }

    private func glanceTitles(in shelf: [ShelfEntry], leaving playing: UUID?) -> [ShelfEntry] {
        Array(shelf.filter { $0.id != playing }.prefix(Self.glanceTitles))
    }

    /// The entry behind a line of the glance. The last line counts items, so it opens nothing.
    public func glanceItem(at line: Int) -> UUID? {
        let playing = glanceTrack?.id
        let ids = (playing.map { [$0] } ?? []) + glanceTitles(in: shelf, leaving: playing).map(\.id)
        return ids.indices.contains(line) ? ids[line] : nil
    }

    /// What the home tile puts first: what's playing, or else what was opened last.
    public var frontOfShelf: ShelfEntry? {
        let shelf = shelf
        let playing = listen.current?.id
        // A document, not a folder, goes to the front: the folder is only where it came from. One this
        // device can open comes first, so the front book's Listen always works.
        return shelf.first { $0.id == playing } ?? items.first { $0.id == playing }.map(ShelfEntry.item)
            ?? shelf.first { !$0.isFolder && !$0.needsConnecting } ?? shelf.first { !$0.isFolder } ?? shelf.first
    }

    /// Stops anything that could write, for when every blob is about to be rewritten under a new key.
    public func stopForKeyChange() async {
        closed = true
        coverCopy = nil
        coverImage = nil
        listen.stop()
        listeningChapters = nil
        forgetPrepared()
        await vault.close()
        await drive?.close()
        // What was loaded goes too, so a screen that outlives its account has nothing of it to show.
        library = ReaderLibrary()
        trash = []
        recentSearches = []
        recentlyDeleted = nil
        unreadable = 0
        hits = []
        query = ""
        searched = nil
        searchFailed = false
        requestedItem = nil
        requestedDriveHit = nil
        linkedItem = nil
        requestedConflict = nil
        requestedArticleEditor = nil
        requestedJournalDay = nil
        linkedHeading = nil
        taskDraft = nil
        journalDrafts.removeAll()
        journalInHome = false
        journalAction = nil
        journal = .empty
        journalLoaded = nil
        journalTodayWords = 0
        homePlace = nil
        homePlaceID = nil
        homeReadingFraction = nil
        notice = nil
        phase = .loading
    }

    @ObservationIgnored private(set) var closed = false
    #if DEBUG
    @ObservationIgnored public var skipsAutomaticLoad = false
    #endif

    public func load() async {
        #if DEBUG
        if skipsAutomaticLoad { return }
        #endif
        guard !closed else { return }
        do {
            // Sync does this too, but "30 days" has to hold on a device that's offline.
            try? await vault.emptyOldTrash()
            let listing = try await vault.libraryForDisplay()
            let loadedTrash = try await vault.trashed()
            #if DEBUG
            if skipsAutomaticLoad { return }
            #endif
            guard !closed else { return }
            let wasTrashed = Set(trash.map(\.item.id))
            let retainedItems = library.items.filter { listing.unreadableIDs.contains($0.id) }
            let retainedFolders = library.folders.filter { listing.unreadableIDs.contains($0.id) }
            let items = listing.items + retainedItems
            library = ReaderLibrary(items: items, folders: listing.folders + retainedFolders, opened: listing.opened)
            if let id = prepared?.id, !listing.items.contains(where: { $0.id == id }) { forgetPrepared(id) }
            trash = loadedTrash
            unreadable = listing.unreadable
            deletedItemIDs.formUnion(loadedTrash.map(\.item.id))
            deletedItemIDs.subtract(items.map(\.id))
            libraryRefreshFailed = false
            showingSavedCopy = false
            phase = .ready
            // Only what this device saw leave the trash for good loses its place. An item that simply
            // hasn't arrived here yet keeps its place from another device.
            let kept = Set(listing.items.map(\.id)).union(trash.map(\.item.id))
            await forgetPlaces(wasTrashed.subtracting(kept))
            // Links and opened files can arrive from another device with the library.
            await drive?.load()
            await loadJournal()
            prewarmRecent()
        } catch {
            guard !closed else { return }
            if phase == .ready {
                libraryRefreshFailed = true
            } else {
                phase = .failed
            }
        }
    }

    /// The last three things read, newest first.
    var lastReads: [UUID] {
        library.items.filter { $0.kind != .journal && library.opened[$0.id] != nil }
            .sorted { library.opened[$0.id]! > library.opened[$1.id]! }
            .prefix(3).map(\.id)
    }

    /// Unseals them ahead of the tap, off the main thread.
    private func prewarmRecent() {
        let ids = lastReads
        Task(priority: .utility) { [vault] in await vault.prewarm(ids) }
    }

    /// Old Home copies stored titles or omitted opening dates. Rebuild those from
    /// the sealed local index so the first tap uses the same shelf as a refresh.
    public func restoreHomeLibrary(
        items: [ReaderItem]?, folders: [ReaderItem], opened: [UUID: Date]?,
        hero: GlanceHero?, cover: ReaderHomeCover?
    ) async {
        guard !closed, phase == .loading else { return }
        await drive?.loadHomeShelf()
        let listing: ReaderListing? = opened == nil ? (try? await vault.list()) : nil
        guard !closed, !Task.isCancelled, phase == .loading else { return }
        if let listing, listing.unreadable == 0 {
            applySavedLibrary(listing.items, folders: listing.folders, opened: listing.opened,
                              hero: hero, cover: cover)
        } else if let items {
            applySavedLibrary(items, folders: folders, opened: opened ?? [:], hero: hero, cover: cover)
        }
    }

    /// Populates the live Reader library from its encrypted saved copy so real, tappable rows
    /// appear immediately on open while the vault refresh runs in the background.
    public func applySavedLibrary(
        _ items: [ReaderItem], folders: [ReaderItem] = [], opened: [UUID: Date] = [:],
        hero: GlanceHero? = nil, cover: ReaderHomeCover? = nil
    ) {
        guard !closed, phase == .loading, library.items.isEmpty, library.folders.isEmpty else { return }
        library = ReaderLibrary(items: items, folders: folders, opened: opened)
        showingSavedCopy = true
        phase = .ready
        if let cover, cover.matches(frontOfShelf?.coverItem), let image = cover.image() {
            coverImage = image
            coverCopy = cover
        }
        if let hero, hero.itemID == frontOfShelf?.id {
            homePlaceID = hero.itemID
            homePlace = hero.detail
            homeReadingFraction = hero.progress
        }
    }

    #if DEBUG
    static let debugFolderID = UUID(uuidString: "00000000-0000-0000-0000-000000000102")!
    static let debugCopyID = UUID(uuidString: "00000000-0000-0000-0000-000000000103")!

    /// Invented content for the screens `-at` opens, in memory only.
    func applyDebugRoute(_ route: String) {
        debugBookRoute = Self.bookRoutes.contains(route) ? route : nil
        if debugBookRoute != nil { return }
        debugRoute = route
        if Self.journalRoutes.contains(route) { return }
        debugPDFRoute = route
        if Self.writingRoutes.contains(route) || route == "publish" {
            sampleWriting = true
            addWritingSample()
        }
        debugPDF = DebugPDF.routes.contains(route) ? DebugPDF(locked: route == "pdf-lock", drawing: route == "draw", shared: route == "marks") : nil
        let now = Date()
        func item(_ id: UUID, _ kind: ReaderItem.Kind, _ title: String, folder: UUID? = nil) -> ReaderItem {
            ReaderItem(id: id, kind: kind, title: title, mime: kind == .file ? "application/pdf" : nil, byteCount: 1_000,
                       createdAt: now, updatedAt: now, listenPosition: 0, folderID: folder)
        }
        let original = item(UUID(uuidString: "00000000-0000-0000-0000-000000000104")!, .file, "scan-uintas.pdf")
        var copy = item(Self.debugCopyID, .file, "scan-uintas.pdf (conflict copy)")
        copy.conflict = ReaderConflict(original: original.id, copyIsOfflineEdit: true, offlineDevice: ReaderConflict.thisDevice,
                                       copyEditedAt: now, originalEditedAt: now.addingTimeInterval(-1_680))
        // The front page's sample already has the folder these screens open.
        if route == "folder", library.folders.contains(where: { $0.id == Self.debugFolderID }) { return }
        library = ReaderLibrary(
            items: library.items + [original, copy, item(UUID(), .note, "Trail notes", folder: Self.debugFolderID),
                                    item(UUID(), .file, "Permit map", folder: Self.debugFolderID)],
            folders: [item(Self.debugFolderID, .folder, "Research")]
        )
        trash = [TrashedItem(item: item(UUID(), .note, "Old packing list"), deletedAt: now.addingTimeInterval(-86_400 * 3))]
    }
    #endif

    /// Records a confirmed refresh failure while keeping the live library interactive.
    public func markRefreshFailed() {
        guard !closed else { return }
        if phase == .ready {
            libraryRefreshFailed = true
        } else {
            phase = .failed
        }
    }

    /// Test/debug helper to seed an empty ready library without touching the vault.
    public func applyEmptyReadyState() {
        guard !closed else { return }
        library = ReaderLibrary()
        trash = []
        libraryRefreshFailed = false
        showingSavedCopy = false
        phase = .ready
    }

    public func search() async {
        guard isSearching else {
            hits = []
            driveHits = []
            searched = nil
            searchFailed = false
            return
        }
        let asked = query
        do {
            let found = try await vault.search(asked)
            guard asked == query else { return }
            // Names in linked Drive folders are on this device, so they come with the library's own.
            let names = await drive?.namesMatching(asked) ?? []
            guard asked == query else { return }
            hits = found
            driveHits = names
            searched = asked
            searchFailed = false
            askedGoogle = nil
        } catch is CancellationError {
            // The person kept typing, and the newer search takes over.
        } catch {
            guard asked == query, !closed else { return }
            hits = []
            searched = asked
            searchFailed = true
        }
    }

    /// The last search stopped partway, which isn't the same as finding nothing.
    public private(set) var searchFailed = false

    /// The words Google was asked to look for inside files. Only when the person chose it: a search of your
    /// own library never goes to Google by itself.
    private(set) var askedGoogle: String?

    func searchInsideDrive() async {
        let asked = query
        guard isSearching, let drive, askedGoogle != asked else { return }
        askedGoogle = asked
        let inside = await drive.contentsMatching(asked)
        guard asked == query else { return }
        driveHits += inside.filter { hit in !driveHits.contains { $0.account == hit.account && $0.entry.id == hit.entry.id } }
    }

    /// What matched in linked Google Drive folders.
    private(set) var driveHits: [DriveSearchHit] = []

    /// The query the hits answer. Until it's the one typed, the search is still running.
    public private(set) var searched: String?

    public var requestedArticleEditor: UUID?

    public func openNewArticle() async -> Bool {
        // Opening New article again reuses an untouched draft instead of leaving a trail of empty
        // "Untitled" ones (walkthrough 2026-12-13).
        if let empty = items.first(where: \.isUntouchedArticleDraft) {
            requestedArticleEditor = empty.id
            requestedItem = empty.id
            return true
        }
        do {
            let item = try await vault.createNote(article: ArticleDraft())
            await load()
            requestedArticleEditor = item.id
            requestedItem = item.id
            return true
        } catch {
            notice = "The article draft couldn’t be created."
            return false
        }
    }

    public var publishArticle: ((ArticleSubmission) async throws -> UUID)?
    public var unpublishArticle: ((UUID, ArticleAudience) async throws -> Void)?
    /// For a doc's own "Web page". Nil where publishing isn't set up.
    public var publishing: (any PublishingService)?
    public var webUsername: (() -> String?)?
    /// The groups an article can go out as. The app sets it, so the Reader never imports Groups. Nil hides the row.
    public var articleGroups: (() async throws -> [ArticleGroupChoice])?
    /// The group a doc belongs to, by the doc's room, if you may publish as it now.
    public var articleGroupOfDoc: ((String) async -> ArticleGroup?)?
    /// What the server has of a public article you published. Throws when it can't say.
    public var articleStanding: ((UUID) async throws -> ArticleStanding)?
    public var articleUsername: (() async -> String?)?

    /// A copy of a group's doc as an article draft of your own. The doc doesn't change.
    /// A doc of one's own as words, to make a group doc from.
    func groupText(of item: ReaderItem) async -> GroupDocText? {
        guard let opened = try? await loadWritingNote(item.id) else {
            notice = "This doc couldn’t be read. Try again."
            return nil
        }
        return GroupDocText.ofWriting(title: item.displayTitle, text: opened.text, photos: opened.photos, source: item.id)
    }

    /// The doc behind a published article, ready to edit. False when it isn't on this phone.
    public func editArticle(publication: UUID) -> ContentRef? {
        guard let item = items.first(where: { $0.article?.publicationID == publication }) else { return nil }
        requestedArticleEditor = item.id
        return ReaderModule.mailAttachment(for: item)?.ref
    }

    func newArticle(title: String, body: String, draft: ArticleDraft?) async throws -> UUID {
        let item = try await vault.createNote(title: title, body: body, article: draft ?? ArticleDraft())
        await load()
        return item.id
    }

    func retitleArticle(_ id: UUID, to title: String) async {
        try? await vault.rename(id, to: title)
        await load()
    }

    public func saveArticleDraft(_ id: UUID, draft: ArticleDraft?) async throws {
        try await vault.updateArticle(id, draft: draft)
        await load()
    }

    public func newNote(in folder: UUID? = nil, title: String = "", body: String = "") async -> ReaderItem? {
        do {
            let item = try await vault.createNote(title: title, folder: folder, body: body)
            await load()
            return item
        } catch {
            notice = "The doc couldn't be created."
            return nil
        }
    }

    public func newFolder(_ title: String, in parent: UUID?) async {
        await change("The folder couldn't be created.") { _ = try await $0.createFolder(title: title, in: parent) }
    }

    public func rename(_ item: ReaderItem, to title: String) async {
        await change("\(item.displayTitle) couldn't be renamed.") { try await $0.rename(item.id, to: title) }
    }

    public func move(_ item: ReaderItem, to folder: UUID?) async {
        do {
            try await vault.move(item.id, to: folder)
            await load()
        } catch let error as ReaderError {
            notice = error.message
        } catch {
            notice = "\(item.displayTitle) couldn't be moved."
        }
    }

    /// For drag and drop, which carries only an ID. Whatever it names has to be here already.
    public func move(id: UUID, to folder: UUID?) async {
        guard let entry = (library.items + library.folders).first(where: { $0.id == id }), library.canMove(entry, to: folder) else { return }
        await move(entry, to: folder)
    }

    public func restore(_ item: ReaderItem) async {
        await change("\(item.displayTitle) couldn't be restored.") { try await $0.restore(item.id) }
    }

    public func deleteForever(_ item: ReaderItem) async {
        await change("\(item.displayTitle) couldn't be deleted.") { try await $0.deleteForever(item.id) }
        if !trash.contains(where: { $0.item.id == item.id }) { await forgetPlaces([item.id]) }
    }

    public func emptyTrash() async {
        let gone = Set(trash.map(\.item.id))
        await change("Recently deleted couldn't be emptied.") { try await $0.emptyTrash() }
        await forgetPlaces(gone.subtracting(trash.map(\.item.id)))
    }

    private func change(_ failure: String, _ work: (ReaderVault) async throws -> Void) async {
        do {
            try await work(vault)
            await load()
        } catch {
            notice = failure
        }
    }

    /// Failing here only costs a place in the list, so it doesn't interrupt the person.
    public func markOpened(_ id: UUID) async {
        #if DEBUG
        if id == debugPDF?.item.id { return }
        #endif
        let date = Date()
        guard (try? await vault.markOpened(id, at: date)) != nil else { return }
        library = library.opening(id, at: date)
    }

    public func currentItem(_ id: UUID) async throws -> ReaderItem {
        try await vault.item(id)
    }

    public func loadNote(_ id: UUID) async throws -> String {
        String(decoding: try await vault.body(of: id), as: UTF8.self)
    }

    /// A note's Markdown for the writing editor. Opening an older doc converts it, which the library
    /// shows as its kept original appearing.
    public func loadMarkdown(_ id: UUID) async throws -> (item: ReaderItem, text: String) {
        let opened = try await loadWritingNote(id)
        return (opened.item, opened.text)
    }

    func loadWritingNote(_ id: UUID) async throws -> (item: ReaderItem, text: String, photos: [NotePhoto]) {
        #if DEBUG
        if let sample = writingSample(id) { return sample }
        #endif
        let opened = try await vault.writingNote(id)
        if opened.item.keptOriginalID != nil, !items.contains(where: { $0.id == opened.item.keptOriginalID }) { await load() }
        return opened
    }

    /// Every reference library merged, as CSL JSON. An empty list when there's none or it won't open.
    public func referenceLibrary() async -> Data {
        (try? await vault.referenceLibrary()) ?? Data("[]".utf8)
    }

    // MARK: Links between docs

    /// Every doc's title, for the writing page to tell a link that leads somewhere from one that doesn't.
    public var docTitles: [String] {
        let notes = items.filter { $0.kind == .note }
        // Old names after the ones in use, so a link written before a rename still reads as a link.
        return notes.map(\.title).filter { !$0.isEmpty } + notes.flatMap { $0.formerTitles ?? [] }
    }

    /// Opens the doc a wiki link names. False when there's no such doc, so the screen can offer to make it.
    public func followWikiLink(_ target: String, heading: String, from source: ReaderItem) -> Bool {
        guard let found = WikiLinks.resolve(target, in: items, near: source.folderID) else { return false }
        linkedHeading = heading.isEmpty ? nil : LinkedHeading(id: found.id, heading: heading)
        linkedItem = found.id
        return true
    }

    /// Makes the doc a link names, beside the doc the link is in, and opens it.
    public func createLinkedDoc(_ title: String, from source: ReaderItem) async {
        do {
            let created = try await vault.createNote(title: title, folder: source.folderID)
            await load()
            linkedItem = created.id
        } catch {
            notice = "The doc couldn't be created."
        }
    }

    public func backlinks(to id: UUID) async throws -> [WikiLinks.Backlink] {
        try await vault.backlinks(to: id)
    }

    /// Strips metadata in memory. The next note save seals the photos and their references together.
    nonisolated static func prepareNotePhotos(_ media: [ChosenMedia], byteBudget: Int) -> (photos: [NotePhoto], failed: Int) {
        var photos: [NotePhoto] = []
        var remaining = byteBudget
        var failed = 0
        for entry in media {
            guard case .photo(let data, _) = entry else { continue }
            guard let clean = ExportImage(data: data) else {
                failed += 1
                continue
            }
            let encodedBytes = NotePhoto.encodedBytes(for: clean.data)
            guard encodedBytes <= remaining else { failed += 1; continue }
            remaining -= encodedBytes
            photos.append(NotePhoto(data: clean.data, isPNG: clean.isPNG))
        }
        return (photos, failed)
    }

    /// A doc's Markdown for export. An older doc is converted in memory only, never saved, since an
    /// export shouldn't change anything.
    public func markdownForExport(_ id: UUID) async -> String? {
        guard let item = try? await vault.item(id), item.kind == .note, let data = try? await vault.body(of: id) else { return nil }
        return ReaderVault.markdownForExport(data, mime: item.mime)
    }

    /// Images local to the Reader, inline in the doc itself, or photos owned by the exported notes.
    public func exportImages(for document: ExportDocument, near folder: UUID?, noteIDs: [UUID] = []) async -> [String: ExportImage] {
        var found = (try? await vault.exportImages(for: document, near: folder)) ?? [:]
        let sources = Set(document.imageSources.prefix(200))
        if sources.contains(where: { $0.hasPrefix("totality-photo:") }) {
            for id in noteIDs {
                for photo in (try? await vault.notePhotos(id)) ?? [] where sources.contains(photo.address) {
                    found[photo.address] = ExportImage(data: photo.data)
                }
            }
        }
        return found
    }

    // MARK: Unsaved writing

    /// Docs whose last save failed. In memory only, for as long as this account is open.
    var unsavedNotes: [UUID: UnsavedNote] = [:]

    // MARK: Versions

    public func versions(of id: UUID) async throws -> [DocVersion] {
        #if DEBUG
        if writingSample(id) != nil { return Self.writingSampleVersions() }
        #endif
        return try await vault.versions(of: id)
    }

    /// Failing here costs only a version, so it doesn't interrupt the person.
    public func snapshot(_ id: UUID) async {
        _ = try? await vault.snapshot(id)
    }

    public func versionText(_ version: DocVersion, of id: UUID) async throws -> String {
        try await vault.versionText(version.id, of: id)
    }

    /// Returns false when the version couldn't be put back.
    public func restoreVersion(_ version: DocVersion, of id: UUID) async -> Bool {
        do {
            try await vault.restoreVersion(version.id, of: id)
            await load()
            await search()
            return true
        } catch {
            notice = "That version couldn't be restored."
            return false
        }
    }

    public func setWordTarget(_ target: Int?, of id: UUID) async -> Bool {
        do {
            try await vault.setWordTarget(target, of: id)
            await load()
            return true
        } catch {
            notice = "The word target wasn't saved."
            return false
        }
    }

    /// The converted doc looks right, so its kept original goes to Recently Deleted.
    public func confirmConversion(_ id: UUID) async -> Bool {
        do {
            try await vault.confirmConversion(id)
            await load()
            return true
        } catch {
            notice = "The original couldn't be moved to Recently deleted."
            return false
        }
    }

    /// Returns false when the save failed, so the editor keeps the text for another try.
    @discardableResult
    public func saveNote(_ id: UUID, title: String, body: String) async -> Bool {
        do {
            try await vault.saveNote(id, title: title, body: body)
            await load()
            await search()
            return true
        } catch {
            notice = "Your latest changes weren't saved."
            return false
        }
    }

    /// For an open note. Returns the version now saved, or nil if the save failed. If the note changed
    /// elsewhere, Markdown notes merge cleanly inline; if it was deleted elsewhere, it reopens what you typed.
    public func saveMarkdown(_ id: UUID, title: String, text: String, basedOn: Date, baseText: String? = nil) async -> NoteSave? {
        await saveNote(id, title: title, body: text, mime: MarkdownText.mime, basedOn: basedOn, baseBody: baseText)
    }

    public func saveNote(_ id: UUID, title: String, body: String, mime: String? = nil, basedOn: Date, baseBody: String? = nil) async -> NoteSave? {
        await saveNote(id, title: title, body: body, mime: mime, basedOn: basedOn, baseBody: baseBody, photos: [])
    }

    func saveNote(_ id: UUID, title: String, body: String, mime: String?, basedOn: Date, baseBody: String?, photos: [NotePhoto]) async -> NoteSave? {
        do {
            let result = try await vault.saveNote(id, title: title, body: body, mime: mime, basedOn: basedOn, baseBody: baseBody, photos: photos)
            await load()
            await search()
            if case .keptAsCopy(let copy) = result {
                notice = "This note was removed on another device. What you typed was kept as \(copy.displayTitle)."
                requestedItem = copy.id
            }
            return result
        } catch {
            notice = "Your latest changes weren't saved."
            return nil
        }
    }

    public func document(of id: UUID) async throws -> ReadableDocument {
        try await vault.document(of: id)
    }

    /// The file itself, decrypted into memory only, for a viewer that needs it whole, like an image.
    public func fileData(of id: UUID) async throws -> Data {
        try await vault.body(of: id)
    }

    /// The file, read a piece at a time as a viewer asks for it. Never written anywhere unsealed.
    public func file(of id: UUID) async throws -> ReaderFile {
        #if DEBUG
        if let sample = debugPDF, sample.item.id == id { return sample.file }
        #endif
        return try await vault.file(of: id)
    }

    public static func askSearchQuery(_ question: String) -> String? {
        let query = question.lowercased()
        let phrase = question.firstMatch(of: /["“]([^"”]+)["”]/).map { String($0.1) }
        let markers = ["mentioning ", "containing ", "about ", "search reader for ", "find in reader "]
        let term = phrase ?? markers.compactMap { marker in
            query.range(of: marker).map { String(query[$0.upperBound...]) }
        }.first
        let cleaned = term?.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) ?? ""
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Text from the selected item, preferring the active listening passage or saved PDF page.
    public func askSearch(_ question: String, includeJournal: Bool) async throws -> [ReaderSearchHit] {
        guard let term = Self.askSearchQuery(question) else { return [] }
        return try await vault.search(term, includeJournal: includeJournal)
    }

    public func askExcerpt(of item: ReaderItem) async throws -> String {
        if let current = listen.current, current.id == item.id {
            let passage = current.script.sentences.dropFirst(listen.sentence).prefix(8).map(\.text).joined(separator: " ")
            if !passage.isEmpty { return String(passage.prefix(1400)) }
        }
        let place = await opening(of: item)
        if item.mime == "application/pdf" {
            let page: Int
            if case .spot(.pdf(let saved)) = place { page = saved } else { page = 0 }
            let body = try await vault.pdfExcerpt(of: item.id, startingAt: page)
            return "Page \(page + 1)\n" + body.prefix(6000)
        }
        if case .spot(.book(let chapter, let progress)) = place,
           let document = try? await vault.document(of: item.id),
           let section = document.sections.first(where: { $0.source == chapter }) {
            let text = section.blocks.map(\.text).joined(separator: "\n")
            return "\(section.title ?? chapter) · \(progress.formatted(.percent))\n" + Self.askPassage(text, progress: progress)
        }
        let text = try await text(of: item.id)
        switch place {
        case .spot(.doc(let scroll, let cursor)):
            return "\(scroll.formatted(.percent)) through document\n" + Self.askPassage(text, progress: scroll, offset: cursor)
        case .listen(let offset):
            return Self.askPassage(text, progress: 0, offset: offset)
        default:
            return Self.askPassage(text, progress: 0)
        }
    }

    static func askPassage(_ text: String, progress: Double, offset: Int = 0) -> String {
        let length = text.utf16.count
        let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
        let position = offset > 0 ? min(length, offset) : Int(Double(length) * fraction)
        let start = max(0, min(length - 6000, position - 1200))
        return String(decoding: text.utf16.dropFirst(start).prefix(6000), as: UTF16.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func text(of id: UUID) async throws -> String {
        try await vault.text(of: id)
    }

    public func importFiles(_ urls: [URL], into folder: UUID? = nil) async {
        var failures: [String] = [], failed: [URL] = []
        let urls = urls.filter { importingFiles.insert($0).inserted }
        defer { importingFiles.subtract(urls) }
        guard let first = urls.first else { return }
        let box = ImportBox(jobs: jobs, names: first.lastPathComponent, count: urls.count)
        for url in urls {
            await box.waitWhilePaused()
            if box.isStopped { break }
            do {
                try await importFile(url, folder: folder) { box.share($0) }
                box.went(true)
                continue
            } catch let error as ReaderError {
                failures.append("\(url.lastPathComponent): \(error.message)")
            } catch {
                failures.append("\(url.lastPathComponent): it couldn't be read.")
            }
            failed.append(url)
            box.went(false)
        }
        let again = failed
        box.settle { [weak self] in Task { [weak self] in await self?.importFiles(again, into: folder) } }
        if !failures.isEmpty { notice = failures.joined(separator: "\n") }
        await load()
    }

    /// Read and sealed a piece at a time, so a file of any size up to 5 GB never sits in memory whole.
    private func importFile(_ url: URL, folder: UUID?, share: @escaping @MainActor (Double) -> Void) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= ReaderVault.maxFileBytes else { throw ReaderError.tooLarge }
        // Refused now, rather than sealed here and then never able to sync. Unknown room doesn't stop it.
        if let storageLeft, let left = await storageLeft(), size > left { throw ReaderError.storageFull }
        let name = url.lastPathComponent
        let shows = size > ImportProgress.shownOver
        if shows { importing = ImportProgress(name: name, fraction: 0) }
        defer { if shows { importing = nil } }
        _ = try await vault.importFile(at: url, filename: name, folder: folder) { fraction in
            Task { @MainActor [weak self] in
                share(fraction)
                guard shows, let self, self.importing?.name == name else { return }
                // Small steps would redraw the bar for nothing.
                if fraction - (self.importing?.fraction ?? 0) >= 0.01 || fraction >= 1 {
                    self.importing = ImportProgress(name: name, fraction: fraction)
                }
            }
        }
    }

    func deletedBatch(with item: ReaderItem) -> [ReaderItem] {
        recentlyDeletedBatch.contains { $0.id == item.id } ? recentlyDeletedBatch : [item]
    }

    /// Deletes what was selected. What couldn't be deleted stays, and says so.
    func delete(_ items: [ReaderItem]) async {
        var done: [ReaderItem] = []
        for item in items {
            await delete(item)
            if recentlyDeleted?.id == item.id { done.append(item) }
        }
        recentlyDeletedBatch = done
        if let last = done.last { recentlyDeleted = last }
    }

    func undoDelete(_ item: ReaderItem) async {
        let items = deletedBatch(with: item)
        recentlyDeleted = nil
        recentlyDeletedBatch = []
        for item in items { await restore(item) }
    }

    public func delete(_ item: ReaderItem) async {
        do {
            for id in try await vault.delete(item.id) {
                listen.remove(id)
                forgetPrepared(id)
            }
            await load()
            recentlyDeleted = item
        } catch {
            notice = "\(item.displayTitle) couldn't be deleted."
        }
    }

    var showsListenPlayer = false
    var listeningChapters: (id: UUID, starts: [(Int, String)])?

    func listeningChapter(for track: ListenTrack) -> String? {
        guard let chapters = listeningChapters, chapters.id == track.id,
              track.script.sentences.indices.contains(listen.sentence) else { return nil }
        let offset = track.script.sentences[listen.sentence].offset
        return chapters.starts.last { $0.0 <= offset }?.1
    }
    public var showsLibraryBar: Bool {
        #if DEBUG
        if debugBookRoute != nil { return false }
        #endif
        return activeReadingID == nil
    }

    var activeReadingID: UUID?
    private var activeReadingToken: UUID?
    var requestedJournalDay: String?
    let playerTimer = ListenSleepTimer()

    func beginReading(_ id: UUID?, token: UUID) {
        if let id {
            if activeReadingToken != token { oversizedCopies.remove(id) }
            activeReadingID = id
            activeReadingToken = token
        } else if activeReadingToken == token {
            activeReadingID = nil
            activeReadingToken = nil
        }
    }

    func endReading(token: UUID) {
        guard activeReadingToken == token else { return }
        activeReadingID = nil
        activeReadingToken = nil
    }

    func visibleReadingID(routeReadingID: UUID?) -> UUID? {
        activeReadingID ?? routeReadingID
    }

    func showsFloatingPlaybackBar(routeOpens: UUID?) -> Bool {
        guard listen.isActive, listen.audioFocus?.summary?.source == nil else { return false }
        if listen.isPreparing { return true }
        return visibleReadingID(routeReadingID: routeOpens) != listen.current?.id
    }

    func openListenPlayer(for id: UUID) async {
        if listen.current?.id != id { await startListening(to: id) }
        if listen.current?.id == id { showsListenPlayer = true }
    }

    public func startListening(to id: UUID) async {
        let opened = listen.open(id, title: title(of: id))
        if let track = await track(for: id) { listen.play(track, opened: opened) } else { listen.cancel(opened) }
    }

    public func addToQueue(_ id: UUID) async {
        guard listen.isActive else { return await startListening(to: id) }
        if let track = await track(for: id) { listen.enqueue(track) }
    }

    /// Reading from a place on the page: `script` is the text the page shows. If Listen is reading
    /// something else, or an older version of this, it starts over from there.
    public func listen(to id: UUID, from offset: Int, on script: ListenScript) async {
        if listen.current?.id == id, listen.current?.script.fingerprint == script.fingerprint {
            listen.jump(to: script.index(at: offset))
        } else {
            let opened = listen.open(id, title: title(of: id))
            if let track = await track(for: id, from: offset) { listen.play(track, opened: opened) } else { listen.cancel(opened) }
        }
    }

    /// Read headings changed, so what's playing is read again from where it is, the new way.
    public func readHeadingsChanged() async {
        // Paused, it carries on the old way until it's played again, rather than starting to speak.
        guard let current = listen.current, current.source == nil, !listen.isPaused,
              current.script.sentences.indices.contains(listen.sentence) else { return }
        let offset = current.script.sentences[listen.sentence].offset
        guard let script = await readAlongScript(of: current.id), script.fingerprint != current.script.fingerprint,
              let track = ListenTrack(id: current.id, title: current.title, script: script, startOffset: offset)
        else { return }
        listen.play(track)
    }

    /// What Listen reads in an item, for following along on its page. It's the same script Listen speaks,
    /// so the highlight and the voice can't drift apart.
    public func readAlongScript(of id: UUID) async -> ListenScript? {
        try? await script(for: id).get()
    }

    /// For an item that's open, where Listen is likely next: the voice loads, and the text is read and
    /// split now rather than after the button is pressed. Only the latest item is kept.
    public func prepareListening(to id: UUID) async {
        listen.warmUp()
        _ = await script(for: id)
    }

    private func title(of id: UUID) -> String {
        (library.items.first { $0.id == id } ?? library.lastOpened.first { $0.id == id } ?? journalItem(id))?.displayTitle ?? ""
    }

    private func track(for id: UUID, from offset: Int? = nil) async -> ListenTrack? {
        do {
            let item = try await vault.item(id)
            var start = offset ?? item.listenPosition
            if offset == nil, BookPage.opens(item.mime), let places {
                let (local, offer) = await places.positions(id)
                // A remote Listen offset must not undo the choice to stay here.
                start = offer == nil ? max(start, local?.listen ?? 0) : (local?.listen ?? 0)
            }
            guard let script = try await script(for: id).get(),
                  let track = ListenTrack(id: id, title: item.displayTitle, script: script, startOffset: start)
            else {
                notice = "There's nothing to read aloud here yet."
                return nil
            }
            return track
        } catch let error as ReaderError {
            notice = error.message
        } catch {
            notice = "This item couldn't be opened."
        }
        return nil
    }

    /// Splitting a long book takes about a second on a phone, so it happens away from the main thread,
    /// and once per version of the text. Nil when the item has nothing to split.
    private func script(for id: UUID) async -> Result<ListenScript?, any Error> {
        let readHeadings = UserDefaults.standard.bool(forKey: ListenSkips.readHeadingsKey)
        if prepared?.id != id || prepared?.readHeadings != readHeadings {
            let vault = self.vault
            prepared = (id, readHeadings, Task {
                let interval = Self.playbackTiming.beginInterval("Reader book preparation")
                defer { Self.playbackTiming.endInterval("Reader book preparation", interval) }
                do {
                    let text = try await vault.text(of: id)
                    let mime = try await vault.item(id).mime
                    let file = try await vault.file(of: id)
                    // Headings and page furniture are found from the file, and left out of what's read.
                    let script = await Task.detached(priority: .userInitiated) {
                        ListenScript(text: text, skipping: ListenSkips.ranges(text: text, file: file, mime: mime, readHeadings: readHeadings))
                    }.value
                    return .success((text, script))
                } catch {
                    return .failure(error)
                }
            })
        }
        guard let prepared else { return .success(nil) }
        let result = await prepared.split.value
        // An edit since, or a failure, means the next ask starts again.
        do {
            let (split, made) = try result.get()
            guard let current = try? await vault.text(of: id), current == split else {
                if self.prepared?.split == prepared.split { self.prepared = nil }
                return await script(for: id)
            }
            return .success(made)
        } catch {
            if self.prepared?.split == prepared.split { self.prepared = nil }
            return .failure(error)
        }
    }

    /// Drops a prepared script, so a deleted item's text doesn't stay in memory.
    private func forgetPrepared(_ id: UUID? = nil) {
        if id == nil || prepared?.id == id { prepared = nil }
    }
}


/// A heading a wiki link named, in the doc it leads to.
public struct LinkedHeading: Equatable, Sendable {
    public let id: UUID
    public let heading: String
}

// MARK: Reading places

extension ReaderModel {
    /// Where to open an item: where the person stopped, or Listen's place when Read along is on and Listen
    /// got further.
    public func opening(of item: ReaderItem) async -> ReadingPlaces.Opening? {
        let readAlong = UserDefaults.standard.bool(forKey: ReaderItemView.readAlongKey)
        let listen = item.listenPosition > 0 ? item.listenPosition : nil
        guard let places else { return readAlong ? listen.map(ReadingPlaces.Opening.listen) : nil }
        if BookPage.opens(item.mime) || item.mime == "application/pdf" {
            let (local, offer) = await places.positions(item.id)
            if offer != nil { return local.map { .spot($0.spot) } }
            let device = ReadingPlaces(places: local.map { [item.id: $0] } ?? [:])
            return device.opening(item.id, listenOffset: listen, readAlong: readAlong, readingOffset: nil)
        }
        return await places.all().opening(item.id, listenOffset: listen, readAlong: readAlong, readingOffset: nil)
    }

    /// Keeps where the person is. `listen` is the same place in Listen's text, when it's known.
    public func remember(_ spot: ReadingPlace.Spot, listen: Int? = nil, for id: UUID) {
        #if DEBUG
        if id == debugPDF?.item.id { return }
        #endif
        guard let places else { return }
        Task { try? await places.remember(spot, listen: listen, for: id) }
    }

    /// Sends held places into the synced record, as the app goes to the background.
    public func publishPlaces() async {
        try? await places?.publish()
    }

    private func forgetPlaces(_ ids: Set<UUID>) async {
        guard let places, !ids.isEmpty else { return }
        try? await places.forget(ids)
    }
}

/// A big file on its way into the Reader.
public struct ImportProgress: Equatable, Sendable {
    /// Smaller files are done before a bar would be seen.
    public static let shownOver = 50 * 1024 * 1024

    public let name: String
    /// From 0 to 1.
    public let fraction: Double
}

extension ReaderItem {
    /// A New article that was opened and left: no title, no words, never published. It's kept (the editor
    /// reuses it), but it never headlines Continue reading or the Home tile (sim walkthrough 2026-12-14).
    var isUntouchedArticleDraft: Bool {
        kind == .note && article != nil && article?.publicationID == nil && displayTitle == "Untitled" && byteCount == 0
    }
}
