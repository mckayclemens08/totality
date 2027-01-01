import Foundation
import Observation
import TotalityCore
import TotalityUI
import WebKit

/// Something already on this device that matches what's being typed.
public struct WebSuggestion: Equatable, Identifiable, Sendable {
    public let title: String
    public let url: URL
    public let isBookmark: Bool

    public var id: URL { url }
}

/// One tab's search.
public struct WebSearchState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case searching, done
        case failed(WebSearchError)
    }

    public var query = ""
    public var category = WebCategory.web
    public var phase = Phase.done
    public var results: [WebResult] = []
    public var partial = false
    public var page = 1
    public var canLoadMore = false
    public var isLoadingMore = false
    /// Why the next page didn't come. What's on screen stays, and nothing is asked again until Retry.
    public var moreFailed: WebSearchError?
}

@MainActor
@Observable
public final class WebTab: Identifiable {
    public enum Showing: Equatable, Sendable {
        case start, results, page
    }

    public let id: UUID
    public let isPrivate: Bool
    public var showing = Showing.start
    public var search = WebSearchState()
    public fileprivate(set) var page: WebPage?
    /// Where this tab is, for a tab that hasn't made its page yet.
    public var address: URL?
    public var savedTitle = ""
    /// A small picture of the page, for the tab grid. Private tabs never have one.
    public var preview: Data?
    /// When that picture was taken, so clearing a stretch of time takes it too.
    var previewDate: Date?

    public init(id: UUID = UUID(), isPrivate: Bool = false) {
        self.id = id
        self.isPrivate = isPrivate
    }

    public var title: String {
        switch showing {
        case .start: "New tab"
        case .results: search.query
        case .page:
            if let title = page?.title, !title.isEmpty { title } else if !savedTitle.isEmpty { savedTitle } else { address?.host() ?? "New tab" }
        }
    }
}

/// How far back Clear History reaches.
public enum WebClearing: CaseIterable, Sendable, Identifiable {
    case lastHour, today, everything

    public var id: Self { self }

    public var label: String {
        switch self {
        case .lastHour: "Last hour"
        case .today: "Today"
        case .everything: "Everything"
        }
    }

    var span: String {
        switch self {
        case .lastHour: "from the last hour"
        case .today: "from today"
        case .everything: "from any time"
        }
    }

    /// Where the stretch being cleared starts. Nil is all of it.
    func cutoff(from now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .lastHour: now.addingTimeInterval(-60 * 60)
        case .today: calendar.startOfDay(for: now)
        case .everything: nil
        }
    }
}

/// What a site can ask to use. Each answer is kept for the site that asked.
public enum WebPermission: String, CaseIterable, Sendable {
    case camera, microphone, location
}

public struct WebSitePermission: Equatable, Identifiable, Sendable {
    public let site: String
    public let kind: WebPermission
    public let isAllowed: Bool

    public var id: String { site + " " + kind.rawValue }
}

/// The browser's state. Nothing here is logged, and a search is only ever sent to the gateway.
@MainActor
@Observable
public final class WebModel {
    /// The most kept on the device. The oldest go first.
    static let historyLimit = 2_000
    /// Lets a burst of pages settle, so the sealed file isn't rewritten for each one.
    private static let savePause = Duration.milliseconds(800)

    public private(set) var tabs: [WebTab]
    public private(set) var currentID: UUID
    public var safety = SafeSearch.moderate
    public var bookmarks: [WebBookmark] {
        removing.isEmpty ? allBookmarks : allBookmarks.filter { bookmark in !removing.contains { $0.id == bookmark.id } }
    }
    private var allBookmarks: [WebBookmark] = []
    /// Bookmarks deleted a moment ago, gone from every list and still undoable.
    public private(set) var removing: [WebBookmark] = []
    @ObservationIgnored private var removal: Task<Void, Never>?
    /// Stands in for WebKit's store in tests.
    @ObservationIgnored var eraseSiteData: ((Date) async -> Void)?
    public private(set) var history: [WebVisit] = []
    public private(set) var isLoaded = false
    /// The bookmarks and history on this iPhone couldn't be read.
    public private(set) var libraryFailed = false
    public private(set) var downloads: [WebDownload] = []
    public var notice: String?
    /// Something reached the Reader, so its library has to look again.
    @ObservationIgnored public var onSentToReader: (() -> Void)?
    /// Makes tasks from pages, through the registry (issue 123, step 4). Nil hides Add to Tasks.
    @ObservationIgnored public var taskMaker: (any TaskMaker)?
    /// A download is in the Reader and the person asked to go there.
    @ObservationIgnored public var onOpenInReader: ((ContentRef) -> Void)?

    @ObservationIgnored private let client: WebSearchClient?
    var askClient: WebSearchClient? { client }
    @ObservationIgnored private let vault: WebVault?
    @ObservationIgnored private let blocker: WebBlocker?
    @ObservationIgnored private let downloadsRoot: URL?
    @ObservationIgnored private let receiver: (any ContentReceiver)?
    @ObservationIgnored private var folder: WebDownloadFolder?
    /// The first preparing of the list, which pages wait for.
    @ObservationIgnored private var blockingReady: Task<Void, Never>?
    /// One for each tab, so a search in one never leaves another's waiting for ever.
    @ObservationIgnored private var searching: [WebTab.ID: Task<Void, Never>] = [:]
    private var settings = WebSettings()
    /// The day the blocking list in use was made. Nil while there's none.
    public private(set) var blockingListDate: Date?
    /// Who things are kept for. Nil for anyone else, and then nothing is.
    private var account: String?
    @ObservationIgnored private var dataStore: WKWebsiteDataStore?
    @ObservationIgnored private var savingHistory: Task<Void, Never>?
    @ObservationIgnored private var savingTabs: Task<Void, Never>?
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(
        client: WebSearchClient?, vault: WebVault? = nil, blocker: WebBlocker? = nil, downloads: URL? = nil,
        receiver: (any ContentReceiver)? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.vault = vault
        self.blocker = blocker
        self.downloadsRoot = downloads
        self.receiver = receiver
        self.now = now
        let first = WebTab()
        tabs = [first]
        currentID = first.id
        refresher.add("device") { [weak self] in
            await self?.load()
            return .done
        }
    }

    /// Brings bookmarks up to date. The app adds the step that syncs with the person's other devices.
    public let refresher = Refresher()

    /// Says who's here. Only the account that owns this device's key has things kept, because its
    /// bookmarks sync under that key. Signed out or anyone else, the browser works and keeps nothing.
    /// Nothing is written until there's something to keep, so an unused browser leaves a device empty
    /// and a new account can still take it over.
    public func use(account: String?) async {
        if account != self.account {
            reset()
            self.account = account
        }
        await load()
    }

    /// What's open belongs to whoever is leaving, so none of it carries over. What they kept stays
    /// sealed on the device for when they're back.
    private func reset() {
        savingHistory?.cancel()
        savingTabs?.cancel()
        searching.values.forEach { $0.cancel() }
        searching = [:]
        for tab in tabs { tab.page?.stop() }
        for download in downloads where download.state == .running { remove(download) }
        let first = WebTab()
        tabs = [first]
        currentID = first.id
        removal?.cancel()
        removing = []
        allBookmarks = []
        history = []
        downloads = []
        settings = WebSettings()
        folder = nil
        dataStore = nil
        notice = nil
        isLoaded = false
        libraryFailed = false
    }

    /// Reads what's sealed on this device. Open tabs come back without loading, and each one loads when
    /// it's next looked at, so reopening the app doesn't fetch every site.
    public func load() async {
        startBlocking()
        guard let vault, let account else {
            isLoaded = true
            return
        }
        do {
            let bookmarks = try await vault.bookmarks()
            // Sync reloads too, and the rest is already in memory, with changes still on their way to disk.
            guard !isLoaded else {
                if account == self.account { allBookmarks = bookmarks }
                return
            }
            let history = try await vault.history(for: account)
            let settings = try await vault.settings(for: account)
            let tabs = try await vault.savedTabs(for: account)
            guard account == self.account, !isLoaded else { return }
            allBookmarks = bookmarks
            self.history = history
            self.settings = settings
            let directory = WebVault.siteID(for: account).uuidString
            folder = downloadsRoot.map { WebDownloadFolder(directory: $0.appendingPathComponent(directory, isDirectory: true)) }
            folder?.discardPartials()
            downloads = folder?.existing().map { WebDownload(finished: $0) } ?? []
            restoreTabs(tabs)
            isLoaded = true
            libraryFailed = false
        } catch {
            libraryFailed = true
        }
    }

    /// True once it's settled that this person gets a browser that keeps nothing.
    public var keepsNothing: Bool { vault != nil && isLoaded && account == nil }

    private func startBlocking() {
        guard let blocker else { return }
        let ready = preparing(blocker)
        Task { [weak self] in
            await ready.value
            // The list in use stays in force while a newer one is fetched and compiled.
            if await blocker.refresh() { self?.use(blocker) }
        }
    }

    /// Gets the list ready before the first page asks for it, once the app is open and quiet. Not while the
    /// phone is saving power or running hot: then it waits for that first page. WebKit keeps what it has
    /// compiled, so a later launch only looks it up.
    @discardableResult
    public func prepareBlockingAhead(
        isLowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) -> Task<Void, Never>? {
        guard let blocker, !isLowPower, heat == .nominal || heat == .fair else { return nil }
        return preparing(blocker)
    }

    @discardableResult
    private func preparing(_ blocker: WebBlocker) -> Task<Void, Never> {
        if let blockingReady { return blockingReady }
        let ready = Task(priority: .utility) { [weak self] in
            await blocker.prepare()
            self?.use(blocker)
        }
        blockingReady = ready
        return ready
    }

    private func use(_ blocker: WebBlocker) {
        blockingListDate = blocker.listDate
        for tab in tabs { tab.page?.rules = blocker.rules }
    }

    private func restoreTabs(_ saved: WebSavedTabs) {
        guard !saved.tabs.isEmpty, tabs.count == 1, tabs[0].showing == .start else { return }
        tabs = saved.tabs.map { tab in
            let restored = WebTab(id: tab.id)
            restored.address = tab.url
            restored.savedTitle = tab.title
            restored.preview = tab.preview
            restored.previewDate = tab.previewDate
            restored.showing = .page
            return restored
        }
        currentID = saved.tabs.first { $0.id == saved.current }?.id ?? tabs[0].id
        wakeCurrent()
    }

    /// Stops writing under a key that's about to change.
    public func stopForKeyChange() async {
        savingHistory?.cancel()
        savingTabs?.cancel()
        await commitRemoval()
        await vault?.close()
        // What was open goes too, so a screen that outlives its account has nothing of it to show.
        reset()
        account = nil
    }

    private func wakeCurrent() {
        let tab = current
        guard tab.showing == .page, tab.page == nil, let address = tab.address else { return }
        page(for: tab).load(address)
    }

    /// The account's own store of cookies and site data, so one person's sign-ins can't reach another's.
    private func store() -> WKWebsiteDataStore {
        if let dataStore { return dataStore }
        let store = account.map { WKWebsiteDataStore(forIdentifier: WebVault.siteID(for: $0)) } ?? .nonPersistent()
        dataStore = store
        return store
    }

    // MARK: Tabs

    public func newTab(isPrivate: Bool = false) {
        let tab = WebTab(isPrivate: isPrivate)
        tabs.append(tab)
        currentID = tab.id
        tabsChanged()
    }

    /// Goes to an open tab from the start page, dropping the blank tab that was showing it.
    public func resume(_ tab: WebTab) {
        let blank = current
        select(tab)
        if blank.id != tab.id, blank.showing == .start, blank.page == nil, !blank.isPrivate { close(blank) }
    }

    public func select(_ tab: WebTab) {
        currentID = tab.id
        wakeCurrent()
        tabsChanged()
    }

    public func close(_ tab: WebTab) {
        searching.removeValue(forKey: tab.id)?.cancel()
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.page?.stop()
        let hadPicture = tab.preview != nil
        tabs.remove(at: index)
        if tabs.isEmpty {
            let fresh = WebTab()
            tabs = [fresh]
            currentID = fresh.id
        } else if tab.id == currentID {
            currentID = tabs[min(index, tabs.count - 1)].id
            wakeCurrent()
        }
        // A closed tab's picture doesn't wait for the pause.
        if hadPicture { saveTabsNow() } else { tabsChanged() }
    }

    private func saveTabsNow() {
        guard let vault, let account, isLoaded else { return }
        savingTabs?.cancel()
        let saved = savedTabs
        savingTabs = Task { try? await vault.saveTabs(saved, for: account) }
    }

    static let previewLimit = 40_000

    /// Takes the pictures of pages from a stretch of time, or all of them.
    private func dropPreviews(since cutoff: Date?) {
        for tab in tabs where tab.preview != nil {
            if let cutoff, let date = tab.previewDate, date < cutoff { continue }
            tab.preview = nil
            tab.previewDate = nil
        }
        saveTabsNow()
    }

    /// Private tabs are never saved, so they can't come back after the app closes.
    private func tabsChanged() {
        guard let vault, let account, isLoaded else { return }
        savingTabs?.cancel()
        savingTabs = Task { [weak self] in
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled, let self else { return }
            try? await vault.saveTabs(self.savedTabs, for: account)
        }
    }

    var savedTabs: WebSavedTabs {
        let kept = tabs.filter { !$0.isPrivate && $0.showing == .page }.compactMap { tab -> WebSavedTabs.Tab? in
            guard let url = tab.page?.url ?? tab.address else { return nil }
            return WebSavedTabs.Tab(id: tab.id, url: url, title: tab.title, preview: tab.preview, previewDate: tab.previewDate)
        }
        return WebSavedTabs(tabs: kept, current: kept.contains { $0.id == currentID } ? currentID : nil)
    }

    // MARK: History

    private func visited(_ url: URL, title: String, in tab: WebTab) {
        // A page can still report in after its tab closed or its account left.
        guard tabs.contains(where: { $0 === tab }) else { return }
        tab.address = url
        if !title.isEmpty { tab.savedTitle = title }
        tabsChanged()
        guard account != nil, isLoaded, !tab.isPrivate, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        if let latest = history.first, latest.url == url {
            history[0].title = title
            history[0].date = now()
        } else {
            history.insert(WebVisit(title: title, url: url, date: now()), at: 0)
            history.removeLast(max(0, history.count - Self.historyLimit))
        }
        saveHistory()
    }

    private func saveHistory() {
        guard let vault, let account, isLoaded else { return }
        savingHistory?.cancel()
        savingHistory = Task { [weak self] in
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled, let self else { return }
            try? await vault.saveHistory(self.history, for: account)
        }
    }

    public func clearHistory(_ reach: WebClearing) {
        let cutoff = reach.cutoff(from: now())
        if let cutoff {
            history.removeAll { $0.date >= cutoff }
        } else {
            history = []
        }
        dropPreviews(since: cutoff)
        savingHistory?.cancel()
        guard let account, isLoaded else { return }
        Task { [vault, history] in try? await vault?.saveHistory(history, for: account) }
    }

    /// History, cookies, sign-ins and saved copies from that stretch, on this device. Bookmarks, downloads
    /// and site permissions stay. False when it isn't known yet whose to clear.
    public func clearBrowsing(_ reach: WebClearing) async -> Bool {
        guard isLoaded else { return false }
        let since = reach.cutoff(from: now()) ?? .distantPast
        clearHistory(reach)
        await erase(since: since)
        return true
    }

    private func erase(since: Date) async {
        if let eraseSiteData { return await eraseSiteData(since) }
        await store().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: since)
    }

    public func forget(_ visit: WebVisit) {
        history.removeAll { $0.id == visit.id }
        saveHistory()
    }

    /// Signs every site out on this device, for this account. False when it isn't known yet whose store
    /// to clear, so the screen can't say it's done.
    public func clearSiteData() async -> Bool {
        guard isLoaded else { return false }
        await erase(since: .distantPast)
        dropPreviews(since: nil)
        return true
    }

    /// Bookmarks and pages already visited, matched here. Nothing typed leaves the device until Go.
    public func suggestions(for typed: String) -> [WebSuggestion] {
        let terms = SearchText.terms(in: typed)
        guard !terms.isEmpty else { return [] }
        func matches(_ title: String, _ url: URL) -> Bool {
            terms.allSatisfy { SearchText.find($0, in: title) != nil || SearchText.find($0, in: url.absoluteString) != nil }
        }
        var seen = Set<URL>()
        var found: [WebSuggestion] = []
        for bookmark in bookmarks where matches(bookmark.title, bookmark.url) && seen.insert(bookmark.url).inserted {
            found.append(WebSuggestion(title: bookmark.displayTitle, url: bookmark.url, isBookmark: true))
        }
        for visit in history where matches(visit.title, visit.url) && seen.insert(visit.url).inserted {
            found.append(WebSuggestion(title: visit.displayTitle, url: visit.url, isBookmark: false))
        }
        return Array(found.prefix(Self.suggestionLimit))
    }

    private static let suggestionLimit = 6

    // MARK: Blocking

    public var unblockedSites: [String] { settings.unblockedSites.sorted() }

    public func isBlocking(_ url: URL?) -> Bool {
        isBlockingOn && (WebSite.key(url).map { !settings.unblockedSites.contains($0) } ?? true)
    }

    /// The switch for every site. A site turned off on its own stays off when this comes back on.
    public var isBlockingOn: Bool { settings.blockingOff != true }

    public func setBlocking(_ isOn: Bool) {
        settings.blockingOff = isOn ? nil : true
        saveSettings()
        for tab in tabs {
            tab.page?.applyRules(for: tab.page?.url)
            tab.page?.reload()
        }
    }

    public func setBlocking(_ isOn: Bool, for site: String) {
        if isOn { settings.unblockedSites.remove(site) } else { settings.unblockedSites.insert(site) }
        saveSettings()
        for tab in tabs where WebSite.key(tab.page?.url) == site {
            tab.page?.applyRules(for: tab.page?.url)
            tab.page?.reload()
        }
    }

    private func saveSettings() {
        guard let account, isLoaded else { return }
        Task { [vault, settings] in try? await vault?.saveSettings(settings, for: account) }
    }

    // MARK: Site permissions

    public var sitePermissions: [WebSitePermission] {
        (settings.permissions ?? [:]).flatMap { site, answers in
            answers.compactMap { kind, allowed in
                WebPermission(rawValue: kind).map { WebSitePermission(site: site, kind: $0, isAllowed: allowed) }
            }
        }
        .sorted { $0.id < $1.id }
    }

    /// The kept answer, or nil when the person hasn't been asked for all of it.
    func permission(_ kinds: [WebPermission], for site: String) -> Bool? {
        let answers = kinds.map { settings.permissions?[site]?[$0.rawValue] }
        if answers.contains(false) { return false }
        return answers.allSatisfy { $0 == true } ? true : nil
    }

    func remember(_ allowed: Bool, _ kinds: [WebPermission], for site: String) {
        var all = settings.permissions ?? [:]
        for kind in kinds { all[site, default: [:]][kind.rawValue] = allowed }
        settings.permissions = all
        saveSettings()
    }

    /// Takes an answer back, so the site has to ask again. Pages that are open reload, which ends any use.
    public func forget(_ permission: WebSitePermission) {
        settings.permissions?[permission.site]?[permission.kind.rawValue] = nil
        if settings.permissions?[permission.site]?.isEmpty == true { settings.permissions?[permission.site] = nil }
        saveSettings()
        for tab in tabs where tab.page != nil { tab.page?.reload() }
    }

    // MARK: Downloads and the Reader

    public func remove(_ download: WebDownload) {
        download.discard()
        downloads.removeAll { $0.id == download.id }
    }

    /// Resolves the exact document shown when Ask was tapped. Private tab text is returned only for
    /// a private selection so Ask can keep its conversation in memory.
    public func pageForAsk(_ id: UUID, inPrivateTab: Bool = false) async throws -> (title: String, body: String)? {
        let tab = current
        guard tab.showing == .page, tab.isPrivate == inPrivateTab, let page = tab.page,
              page.askID == id, page.canReadDisplayedPage else { return nil }
        let text = try await page.readableText()
        guard !Task.isCancelled, current === tab, tab.showing == .page,
              page.askID == id, page.canReadDisplayedPage else { return nil }
        return text
    }

    var canSaveToReader: Bool { !current.isPrivate && receiver != nil }

    /// Goes through the registry, so Web hands over a note and never learns how the Reader keeps it.
    public func saveToReader() async {
        await saveToReader(in: current.id, document: current.page?.askID)
    }

    func saveToReader(in tabID: UUID, document: UUID?) async {
        let tab = current
        guard !tab.isPrivate else { return }
        guard let receiver else {
            notice = "The Reader isn't available right now."
            return
        }
        guard tab.id == tabID, tab.showing == .page, let page = tab.page,
              page.askID == document, page.canReadDisplayedPage else {
            notice = "This page has no text to save."
            return
        }
        do {
            let text = try await page.readableText()
            guard !Task.isCancelled, tabs.contains(where: { $0 === tab }), tab.showing == .page,
                  page.askID == document, page.canReadDisplayedPage else { return }
            guard !text.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                notice = "This page has no text to save."
                return
            }
            _ = try await receiver.receive(noteTitled: text.title, body: text.body)
            onSentToReader?()
            notice = "Saved to Reader."
        } catch {
            notice = "This page wasn't saved."
        }
    }

    /// Hands the file over the first time, then opens it there. A file that's already in the Reader
    /// goes back to the same document, unless it's been deleted there.
    public func openInReader(_ download: WebDownload) async {
        guard let receiver else { return }
        do {
            let kept = if let sent = download.inReader { try await receiver.current(sent) } else { nil as ContentRef? }
            let ref = if let kept { kept } else { try await receiver.receive(file: Data(contentsOf: download.file), named: download.filename) }
            download.inReader = ref
            onOpenInReader?(ref)
        } catch {
            notice = "The Reader couldn't take this file."
        }
    }

    /// Every running download as one number, or nil when none is running.
    public var downloadProgress: Double? {
        let running = downloads.filter { $0.state == .running }
        return running.isEmpty ? nil : running.map(\.progress).reduce(0, +) / Double(running.count)
    }

    /// True while there's a download to show, running or ended and not looked at yet.
    public var showsDownloadStatus: Bool {
        downloads.contains { $0.state == .running || !$0.wasSeen }
    }

    /// Anything still running keeps its marker, so its ending gets seen too.
    public func downloadsSeen() {
        for download in downloads where download.state != .running { download.wasSeen = true }
    }

    // MARK: Bookmarks

    public var folders: [String] {
        Array(Set(bookmarks.map(\.folder).filter { !$0.isEmpty })).sorted()
    }

    public func bookmark(for url: URL?) -> WebBookmark? {
        guard let url else { return nil }
        return bookmarks.first { $0.url == url }
    }

    public func saveBookmarkForAsk(title: String, url: URL) async throws -> WebBookmark? {
        guard let vault, let account, isLoaded, !current.isPrivate else { return nil }
        let bookmark = WebBookmark(title: title, url: url, updatedAt: now())
        guard try await vault.insertForAsk(bookmark) else { return nil }
        let refreshed = try await vault.bookmarks()
        guard account == self.account else { return nil }
        allBookmarks = refreshed
        return bookmark
    }

    public func undoBookmarkForAsk(_ original: WebBookmark) async throws -> Bool {
        guard let vault, let account, isLoaded, try await vault.undoForAsk(original) else { return false }
        let refreshed = try await vault.bookmarks()
        guard account == self.account else { return false }
        allBookmarks = refreshed
        return true
    }

    /// Saving a page that's already saved gives back that bookmark instead of a second one.
    @discardableResult
    public func addBookmark(title: String, url: URL, folder: String = "") async -> WebBookmark? {
        // Saving it again takes back a deletion that's still waiting.
        removing.removeAll { $0.url == url }
        if let saved = bookmark(for: url) { return saved }
        await changeBookmarks("The bookmark wasn't saved.") { vault in
            try await vault.save(WebBookmark(title: title, url: url, folder: folder, updatedAt: self.now()))
        }
        return bookmark(for: url)
    }

    /// Changes a bookmark's name, address and folder. False, with why in `notice`, when the address can't be used.
    public func edit(_ bookmark: WebBookmark, title: String, address: String, folder: String) async -> Bool {
        var url = bookmark.url
        if address != bookmark.url.absoluteString {
            guard case .address(let parsed) = WebAddress.parse(address), ["http", "https"].contains(parsed.scheme?.lowercased() ?? "") else {
                notice = "That isn't a web address."
                return false
            }
            url = parsed
        }
        guard !bookmarks.contains(where: { $0.url == url && $0.id != bookmark.id }) else {
            notice = "That address is already bookmarked."
            return false
        }
        var changed = bookmark
        changed.title = title
        changed.url = url
        changed.folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        await save(changed)
        return true
    }

    public func move(_ moved: [WebBookmark], to folder: String) async {
        let folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        for var bookmark in moved where bookmark.folder != folder {
            bookmark.folder = folder
            await save(bookmark)
        }
    }

    /// Hides them now and deletes them once Undo has had its five seconds.
    public func removeWithUndo(_ doomed: [WebBookmark]) async {
        // A second deletion while the bar is up joins it, so one Undo puts all of them back.
        removal?.cancel()
        removing += doomed.filter { bookmark in !removing.contains { $0.id == bookmark.id } }
        let seconds = NoticeDuration.undo
        removal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.commitRemoval() }
        }
    }

    public func undoRemoval() {
        removal?.cancel()
        removing = []
    }

    public func commitRemoval() async {
        let doomed = removing
        removal?.cancel()
        for bookmark in doomed { await remove(bookmark) }
        removing.removeAll { gone in doomed.contains { $0.id == gone.id } }
    }

    public func save(_ bookmark: WebBookmark) async {
        var changed = bookmark
        changed.updatedAt = now()
        await changeBookmarks("The bookmark wasn't saved.") { try await $0.save(changed) }
    }

    public func remove(_ bookmark: WebBookmark) async {
        await changeBookmarks("The bookmark wasn't removed.") { try await $0.delete(bookmark.id) }
    }

    private func changeBookmarks(_ failure: String, _ change: (WebVault) async throws -> Void) async {
        guard let vault, account != nil, isLoaded else {
            notice = failure
            return
        }
        do {
            try await change(vault)
            allBookmarks = try await vault.bookmarks()
        } catch {
            notice = failure
        }
    }

    /// The home tile: the newest bookmarks, and never history.
    public var glance: ModuleGlance? {
        guard isLoaded else { return nil }
        guard !bookmarks.isEmpty else { return ModuleGlance(lines: ["No bookmarks yet"], isQuiet: true) }
        return ModuleGlance(lines: bookmarks.map(\.displayTitle))
    }

    /// The bookmark behind a line of the glance.
    public func glanceBookmark(at line: Int) -> WebBookmark? {
        bookmarks.indices.contains(line) ? bookmarks[line] : nil
    }

    /// A bookmark on the home page opens in a normal tab of its own, so it can't replace a page the
    /// person left open or land in a private tab.
    public func openFromHome(_ bookmark: WebBookmark) {
        if current.isPrivate || current.showing != .start { newTab() }
        open(bookmark.url)
    }

    /// Normal tabs with something in them. Only the number reaches the home page.
    public var openTabCount: Int {
        tabs.filter { !$0.isPrivate && $0.showing != .start }.count
    }

    public var current: WebTab {
        tabs.first { $0.id == currentID } ?? tabs[0]
    }

    /// The box at the top: an address opens, and anything else is a search.
    public func submit(_ text: String) {
        keepTab()
        switch WebAddress.parse(text) {
        case .address(let url): open(url)
        case .search(let query): search(query)
        case nil: break
        }
    }

    /// A panel the home page asked for, for when Web comes up.
    public enum Panel: Sendable { case tabs, downloads, search, bookmarks, privacy }
    public var requestedPanel: Panel?

    /// Web in the home search: bookmarks only. History stays inside Web, as it does on the home tile.
    public func searchHits(_ query: String) -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        return bookmarks
            .filter { bookmark in
                let text = bookmark.title + " " + bookmark.url.absoluteString + " " + bookmark.folder
                return terms.allSatisfy { SearchText.find($0, in: text) != nil }
            }
            .map { SearchHit(module: .web, itemID: $0.url.absoluteString, title: $0.title.isEmpty ? ($0.url.host() ?? $0.url.absoluteString) : $0.title, detail: $0.url.host(), date: $0.updatedAt) }
    }

    private var visiting: UUID?

    /// The tab on screen was opened by a link from another part of the app, and closes on Done.
    public var isFromLink: Bool { visiting == currentID }

    /// Going somewhere else in a tab opened for one page makes it the person's own.
    private func keepTab() {
        if visiting == currentID { visiting = nil }
    }

    /// A page opened from another part of the app, and the tab that was showing before it.
    public struct Visit: Equatable, Sendable {
        let tab: UUID
        let before: UUID
    }

    @discardableResult
    public func openInPrivateTab(_ url: URL) -> Visit {
        let before = currentID
        newTab(isPrivate: true)
        open(url)
        visiting = currentID
        return Visit(tab: currentID, before: before)
    }

    /// Going back to where the page was opened from closes it, and leaves Web as it was.
    public func end(_ visit: Visit) {
        guard visiting == visit.tab, let tab = tabs.first(where: { $0.id == visit.tab }) else { return }
        visiting = nil
        let wasShowing = currentID == tab.id
        close(tab)
        if wasShowing, let before = tabs.first(where: { $0.id == visit.before }) { select(before) }
    }

    public func open(_ url: URL, in tab: WebTab? = nil) {
        if tab == nil || tab?.id == currentID { keepTab() }
        let tab = tab ?? current
        page(for: tab).load(url)
        tab.address = url
        tab.showing = .page
    }

    private func page(for tab: WebTab) -> WebPage {
        if let page = tab.page { return page }
        let page = WebPage(configuration: WebPage.configuration(isPrivate: tab.isPrivate, store: store()), isPrivate: tab.isPrivate)
        attach(page, to: tab)
        return page
    }

    private func attach(_ page: WebPage, to tab: WebTab) {
        tab.page = page
        page.isUnblocked = { [weak self] site in
            guard let settings = self?.settings else { return false }
            return settings.blockingOff == true || settings.unblockedSites.contains(site)
        }
        page.onPermission = { [weak self, weak page] site, kinds in
            guard let self, let page else { return false }
            // A private tab keeps no answer.
            if !page.isPrivate, let kept = self.permission(kinds, for: site) { return kept }
            guard let allowed = await page.askPermission(kinds, for: site) else { return false }
            if !page.isPrivate { self.remember(allowed, kinds, for: site) }
            return allowed
        }
        page.rules = blocker?.rules
        page.rulesBeforeLoading = { [weak self] in
            guard let self, let blocker = self.blocker else { return nil }
            await self.preparing(blocker).value
            return blocker.rules
        }
        page.onDownload = { [weak self] task, name in
            guard let self else { return nil }
            let taken = Set(self.downloads.map(\.filename))
            guard let file = try? self.folder?.destination(for: name, taken: taken), let partial = try? self.folder?.partial(for: file) else {
                self.notice = "This file wasn't saved. Downloads are kept only for the account that owns this device."
                return nil
            }
            self.downloads.insert(WebDownload(file: file, partial: partial, task: task), at: 0)
            return partial
        }
        page.onFollow = { [weak self, weak tab] in
            if let self, let tab, self.visiting == tab.id { self.visiting = nil }
        }
        page.onVisit = { [weak self, weak tab] url, title in
            guard let self, let tab else { return }
            self.visited(url, title: title, in: tab)
        }
        page.onPreview = tab.isPrivate ? nil : { [weak self, weak tab] data in
            guard let self, let tab, self.tabs.contains(where: { $0 === tab }) else { return }
            guard data.count <= Self.previewLimit else { return }
            tab.preview = data
            tab.previewDate = self.now()
            self.tabsChanged()
        }
        page.onNewTab = { [weak self, weak tab] configuration, _ in
            guard let self, let tab else { return nil }
            let opened = WebTab(isPrivate: tab.isPrivate)
            let page = WebPage(configuration: configuration, isPrivate: tab.isPrivate)
            self.attach(page, to: opened)
            opened.showing = .page
            self.tabs.append(opened)
            self.currentID = opened.id
            return page.webView
        }
        page.onOpenInTab = { [weak self, weak tab] url, isPrivate in
            guard let self, let tab else { return }
            let opened = WebTab(isPrivate: isPrivate || tab.isPrivate)
            self.tabs.append(opened)
            self.open(url, in: opened)
            self.currentID = opened.id
            self.tabsChanged()
        }
    }

    public func search(_ query: String, category: WebCategory? = nil) {
        let tab = current
        let category = category ?? tab.search.category
        var state = WebSearchState()
        state.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        state.category = category
        state.phase = .searching
        tab.search = state
        tab.showing = .results
        searching[tab.id]?.cancel()
        searching[tab.id] = Task { [weak self] in await self?.run(in: tab, page: 1) }
    }

    public func choose(_ category: WebCategory) {
        guard current.search.category != category else { return }
        search(current.search.query, category: category)
    }

    public func retry() {
        search(current.search.query)
    }

    public func loadMore() {
        let tab = current
        guard tab.search.canLoadMore, !tab.search.isLoadingMore, tab.search.phase == .done else { return }
        tab.search.isLoadingMore = true
        tab.search.moreFailed = nil
        searching[tab.id] = Task { [weak self] in await self?.run(in: tab, page: tab.search.page + 1) }
    }

    private func run(in tab: WebTab, page: Int) async {
        let wanted = tab.search
        guard let client else {
            tab.search.phase = .failed(.signedOut)
            return
        }
        do {
            let answer = try await client.search(wanted.query, category: wanted.category, page: page, safety: safety)
            guard !Task.isCancelled, tab.search.query == wanted.query, tab.search.category == wanted.category else { return }
            let seen = Set(tab.search.results.map(\.url))
            let fresh = answer.results.filter { !seen.contains($0.url) }
            tab.search.results += fresh
            tab.search.partial = answer.partial
            tab.search.page = page
            tab.search.canLoadMore = !fresh.isEmpty && page < Self.lastPage
            tab.search.isLoadingMore = false
            tab.search.phase = .done
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, tab.search.query == wanted.query else { return }
            tab.search.isLoadingMore = false
            if tab.search.results.isEmpty {
                tab.search.phase = .failed(error as? WebSearchError ?? .unavailable)
            } else {
                tab.search.moreFailed = error as? WebSearchError ?? .unavailable
            }
        }
    }

    /// The gateway refuses pages past this.
    private static let lastPage = 10

    /// Thumbnails come through the server, and never directly from the image's site.
    public func thumbnail(_ thumbnail: WebThumbnail) async -> Data? {
        try? await client?.image(thumbnail)
    }

    public func openOnPublicSearch() {
        if let url = WebAddress.publicSearch(current.search.query) { open(url) }
    }

    /// Back goes through the page's history, then to the results it came from, then to the start.
    public func goBack() {
        let tab = current
        if tab.showing == .page, let page = tab.page, page.canGoBack {
            page.goBack()
        } else if tab.showing == .page, !tab.search.query.isEmpty {
            tab.showing = .results
        } else {
            tab.showing = .start
        }
    }

    public func goForward() {
        let tab = current
        if tab.showing != .page, tab.page?.url != nil {
            tab.showing = .page
        } else {
            tab.page?.goForward()
        }
    }

    public var canGoBack: Bool {
        current.showing != .start
    }

    public var canGoForward: Bool {
        let tab = current
        return tab.showing == .page ? tab.page?.canGoForward == true : tab.page?.url != nil
    }

    #if DEBUG
    /// Invented pages and bookmarks for photographs. Nothing is fetched, and with no account nothing is kept.
    public func applyDebugState(_ screen: String?, state: String) {
        guard ["sample", "normal", "empty", "offline", "failed"].contains(state) else { return }
        // First time: a new tab with nothing open and nothing kept.
        if state == "empty" {
            allBookmarks = []
            tabs = [WebTab()]
            currentID = tabs[0].id
            return
        }
        libraryFailed = state == "failed"
        let date = now()
        allBookmarks = [
            ("Avalanche forecast", "https://utahavalanchecenter.org", ""), ("Forest Service roads", "https://fs.usda.gov", "Trip planning"),
            ("Trail conditions", "https://trails.example", "Trip planning"),
        ].compactMap { title, address, folder in
            URL(string: address).map { WebBookmark(id: UUID(), title: title, url: $0, folder: folder, updatedAt: date) }
        }
        // Newest last, and the start page shows the newest first. Each address draws its own picture.
        tabs = [("REI, fuel", "fuel"), ("Cabin rentals", "stay"), ("Lake Blanche", "peak"), ("Canyon forecast", "forecast")].map { title, site in
            let tab = WebTab()
            tab.savedTitle = title
            tab.address = URL(string: "https://\(site).example")
            tab.showing = .page
            return tab
        }
        let blank = WebTab(isPrivate: false)
        blank.address = URL(string: "https://canyon.example")
        tabs.append(blank)
        currentID = blank.id
        switch screen {
        case "web-results":
            var search = WebSearchState()
            search.query = "naomi peak trail"
            search.results = [
                ("Naomi Peak National Recreation Trail", "fs.usda.gov", "6 miles there and back to the highest point in the Bear River Range."),
                ("Naomi Peak in winter", "canyonpost.example", "What changes once the road closes at the gate."),
            ].compactMap { title, site, about in
                URL(string: "https://\(site)").map { WebResult(title: title, url: $0, site: site, snippet: about) }
            }
            blank.search = search
            blank.showing = .results
        case "page", "page-http":
            let isPlain = screen == "page-http"
            let tab = WebTab(isPrivate: isPlain)
            tabs.append(tab)
            currentID = tab.id
            let body = isPlain ? "<h2>Old trail maps</h2><p>Scans from 1954 to 1971.</p>"
                : "<h1>Naomi Peak trail</h1><p>The trail starts at Tony Grove and climbs 1,900 feet to 9,979 feet.</p>"
            let page = page(for: tab)
            page.webView.loadHTMLString(
                "<meta name=viewport content='width=device-width'><body style='font:18px Georgia;padding:24px'>\(body)</body>",
                baseURL: URL(string: isPlain ? "http://oldtrails.example" : "https://fs.usda.gov"))
            tab.showing = .page
            if isPlain {
                visiting = tab.id
                page.leaving = URL(string: "maps://?q=trail")
            }
        case "tabs":
            requestedPanel = .tabs
        case "bookmarks":
            history = [("Naomi Peak trail", "https://fs.usda.gov/naomi", 0.0), ("Cabin rentals", "https://cabins.example", 86_400)]
                .compactMap { title, address, ago in
                    URL(string: address).map { WebVisit(title: title, url: $0, date: date.addingTimeInterval(-ago)) }
                }
            requestedPanel = .bookmarks
        case "downloads":
            downloads = [WebDownload(finished: URL(fileURLWithPath: "/sample/tony-grove-map.pdf"), bytes: 2_100_000)]
            requestedPanel = .downloads
        case "webpriv":
            settings.permissions = ["https://maps.example": ["location": true], "https://meet.example": ["camera": false]]
            requestedPanel = .privacy
        default:
            break
        }
    }
    #endif
}
