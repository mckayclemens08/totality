import SwiftUI
import TotalityCore
import TotalityUI
import WebKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Seconds since the library tap (screen entry for direct launches) and the first timing event.
/// Neither the document nor its ID is written to the log.
@MainActor
enum WritingTiming {
    #if DEBUG
    private static let launched = ProcessInfo.processInfo.systemUptime
    private static var tapped = 0.0
    private static var lines = ""

    private static var pending: UUID?

    static func tappedRow(_ id: UUID) {
        pending = id
        tap()
    }

    static func entered(_ id: UUID) {
        if pending != id { tap() }
        pending = nil
        mark("screen")
    }

    static func tap() {
        _ = launched
        tapped = ProcessInfo.processInfo.systemUptime
        mark("tap")
    }

    static func mark(_ step: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let line = String(format: "TLDOC %@ %.3f (app %.3f)\n", step, tapped == 0 ? 0 : now - tapped, now - launched)
        print(line, terminator: "")
        lines += line
        try? lines.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("tl-writing-timing.txt"), atomically: true, encoding: .utf8)
    }
    #else
    static func tappedRow(_: UUID) {}
    static func entered(_: UUID) {}
    static func tap() {}
    static func mark(_: String) {}
    #endif
}

/// Runs one doc's writing page. The page holds the text while it's open. It sends the text here after
/// every pause in typing, and on request, and this keeps the latest copy so a save never waits on the page.
@MainActor
@Observable
final class WritingEditorController: NSObject {
    enum Phase: Equatable {
        case starting, ready
        case failed(String)
    }

    private static let startupLimit: Duration = .seconds(12)

    var privateJournal = false
    private(set) var phase = Phase.starting
    /// Goes up whenever newer text has arrived, so the screen knows there's something to save.
    private(set) var revision = 0
    private(set) var format = WritingFormat()
    /// Set when the person asks for a link. The screen asks for the address and clears it.
    var linkRequest: String?
    private(set) var stats = WritingStats()
    private(set) var outline: [WritingHeading] = []
    private(set) var labels: [WritingLabel] = []
    private(set) var style = WritingStyle.apa
    private(set) var matches = WritingMatches()
    /// Goes up each time Command-F is pressed in the page.
    private(set) var findRequests = 0
    private(set) var settings = WritingSettings()
    private(set) var slash = WritingSlashState()
    /// The "@" being typed, if any.
    private(set) var mention = WritingSlashState()

    /// Words added since the doc opened, as they're typed. Deleting doesn't take any back.
    @ObservationIgnored var onWordsWritten: ((Int) -> Void)?
    @ObservationIgnored private var countedWords: Int?

    /// Where links the page asks to open go. They've already been checked.
    @ObservationIgnored var onOpen: ((URL) -> Void)?
    /// Where a tapped synced block goes: its source's room, and which copy of it in the doc.
    @ObservationIgnored var onSynced: ((String, Int) -> Void)?
    /// The synced blocks' source rooms the doc refers to now.
    private(set) var syncedRooms: [String] = []
    /// A tag in the words was tapped.
    @ObservationIgnored var onTag: ((String) -> Void)?
    /// The words were tapped before the page was ready.
    @ObservationIgnored private var wantsFocus = false
    /// Where a followed wiki link goes: the title it names and the heading, if any.
    @ObservationIgnored var onWikiLink: ((String, String) -> Void)?
    /// Pulling the page down reads the doc again.
    @ObservationIgnored var onRefresh: (() async -> Void)?
    /// A comment's words were tapped.
    @ObservationIgnored var onMark: ((UUID) -> Void)?
    /// What was last painted, put back if the page starts again.
    @ObservationIgnored private var marks: [WritingMarkSpan] = []
    /// What choosing words offers beside the system's own Copy.
    @ObservationIgnored private var passages: (actions: [BookAction], pick: (BookAction) -> Void)?
    /// Where the person is: the cursor's place in the text, and how far down, from 0 to 1.
    @ObservationIgnored var onPlace: ((Int, Double) -> Void)?
    /// Where to put the cursor and the scroll once the doc is on the page, the first time only.
    @ObservationIgnored var startPlace: (cursor: Int, scroll: Double)?

    /// Observed, so the view on screen picks the page up when it's made after the view is.
    private(set) var webView: WKWebView?
    @ObservationIgnored private var latestText = ""
    private var pageRevision = 0
    private var typedRevision = 0
    /// Something typed hasn't reached Swift yet: the page sends its words after a short pause.
    var hasPendingTyping: Bool { typedRevision > pageRevision }
    @ObservationIgnored private var pageReady = false
    @ObservationIgnored private var readinessDeadline: Task<Void, Never>?
    @ObservationIgnored private var expectingLoad = false
    /// The look the page has on now.
    @ObservationIgnored private var wearsDark = false
    @ObservationIgnored private var options: [String: Any] = [:]
    @ObservationIgnored private var hasText = false
    @ObservationIgnored private var rules: WritingRules
    @ObservationIgnored private var lastLibraryData: Data?

    init(rules: WritingRules = .shared) {
        self.rules = rules
    }

    /// The text as of the last time the page sent it.
    var text: String { latestText }

    /// Makes the page once. The doc goes in when it's ready.
    func start() async {
        guard webView == nil else { return }
        WritingTiming.mark("start")
        // The page kept ready, if there is one: it has never had a doc in it.
        if rules === WritingRules.shared { WritingPagePool.shared.opening(self) }
        let spare = rules === WritingRules.shared ? WritingPagePool.shared.take() : nil
        var resources: (script: String, style: String)?
        var made = spare
        if made == nil {
            guard let found = await WritingPage.bundledResources.value else {
                phase = .failed("The writing page is missing from this build.")
                return
            }
            guard let list = await rules.list() else {
                phase = .failed("The writing page couldn't be shut off from the internet, so it didn't open.")
                return
            }
            guard webView == nil, !Task.isCancelled else { return }
            WritingTiming.mark("rules")
            resources = found
            made = WritingPagePool.page(rules: list)
        }
        guard let (view, relay) = made else { return }
        relay.controller = self
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        #if os(iOS)
        view.privateJournal = privateJournal
        view.passages = passages
        view.isOpaque = false
        // Clear, so the page sits on the backdrop.
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.keyboardDismissMode = .interactive
        view.scrollView.contentInsetAdjustmentBehavior = .never
        #else
        view.underPageBackgroundColor = Theme.current.bg.platformColor
        view.allowsMagnification = false
        #endif
        webView = view
        #if os(iOS)
        if let onRefresh {
            let pull = UIRefreshControl()
            pull.addAction(UIAction { [weak pull] _ in
                Task { await onRefresh(); pull?.endRefreshing() }
            }, for: .valueChanged)
            view.scrollView.refreshControl = pull
        }
        #endif
        WritingTiming.mark(spare == nil ? "webview" : "warm page")
        if let resources {
            loadPage(view, resources: resources)
            return
        }
        // Already loading, or loaded. Its first load may still be waiting to be let through.
        expectingLoad = !relay.isReady
        wearsDark = relay.isDark
        if relay.isReady {
            receive(.ready)
        } else {
            armDeadline(view)
        }
    }

    private func loadPage(_ view: WKWebView, resources: (script: String, style: String)) {
        pageReady = false
        wearsDark = ThemeStore.shared.isDark
        phase = .starting
        expectingLoad = true
        armDeadline(view)
        let html = WritingPage.document(script: resources.script, style: resources.style)
        WritingTiming.mark("WebKit load requested")
        view.loadHTMLString(html, baseURL: nil)
    }

    private func armDeadline(_ view: WKWebView) {
        readinessDeadline?.cancel()
        readinessDeadline = Task { @MainActor [weak self, weak view] in
            guard (try? await Self.waited(for: { self?.pageReady ?? true })) == false else { return }
            guard let self, let view, self.webView === view, !self.pageReady else { return }
            self.phase = .failed("The editor took too long to open. Your document is still saved.")
        }
    }

    /// Waits for the page, and says whether it answered. The limit is counted in pauses this app was awake for, not
    /// read off a clock: after the app was suspended or the main thread was busy, the page's answer is still queued,
    /// and it gets its turn before the page is called too slow.
    static func waited(
        for answered: @MainActor () -> Bool, limit: Duration = startupLimit, step: Duration = .milliseconds(20),
        pause: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> Bool {
        var spent = Duration.zero
        while !answered() {
            guard spent < limit else { return false }
            try await pause(step)
            spent += step
        }
        return true
    }

    /// Puts a doc in the page, replacing what's there.
    func load(
        _ text: String, placeholder: String = "Start writing", settings: WritingSettings = WritingSettings(),
        library: Data = Data("[]".utf8), docs: [String] = [], photos: [NotePhoto] = [], readOnly: Bool = false
    ) {
        latestText = text
        hasText = true
        pageRevision = 0
        typedRevision = 0
        countedWords = nil
        slash = WritingSlashState()
        mention = WritingSlashState()
        lastLibraryData = library
        self.settings = settings
        options = ["placeholder": placeholder, "settings": settings.dictionary, "library": Self.items(library),
                   "docs": docs, "photos": Self.photoURLs(photos), "readOnly": readOnly]
        revision += 1
        sendLoad()
    }

    /// Puts the app's colours on the open page. The page sits on the app's backdrop, so without this its
    /// words would stay black when the app goes dark.
    func wear(isDark: Bool) {
        guard pageReady, let webView, wearsDark != isDark else { return }
        wearsDark = isDark
        #if os(macOS)
        webView.underPageBackgroundColor = Theme.current.bg.platformColor
        #endif
        Task {
            _ = try? await webView.callAsyncJavaScript(
                "for (const [name, value] of Object.entries(colours)) document.documentElement.style.setProperty(name, value)",
                arguments: ["colours": WritingPage.colours()], in: nil, contentWorld: .page
            )
        }
    }

    private func sendLoad() {
        wear(isDark: ThemeStore.shared.isDark)
        guard pageReady, hasText, let webView else { return }
        Task {
            do {
                _ = try await webView.callAsyncJavaScript(
                    "window.totality.load(text, options)", arguments: ["text": latestText, "options": options],
                    in: nil, contentWorld: .page
                )
                WritingTiming.mark("doc in page")
                if let place = startPlace {
                    startPlace = nil
                    _ = await call("restore", ["cursor": place.cursor, "scroll": place.scroll])
                }
                // Drawn before it takes the place of the words standing there. The timer is for a page that
                // isn't on screen, which draws no frames.
                _ = try? await webView.callAsyncJavaScript(
                    "await document.fonts.ready; await new Promise((done) => { setTimeout(done, 100); requestAnimationFrame(() => requestAnimationFrame(done)); })",
                    arguments: [:], in: nil, contentWorld: .page
                )
                phase = .ready
                WritingTiming.mark(options["readOnly"] as? Bool == true ? "reading" : "typing")
                // The next page is made once this one has finished, so the two never load at once.
                Task { await WritingPagePool.shared.refill() }
                if wantsFocus {
                    wantsFocus = false
                    focus()
                }
            } catch {
                phase = .failed("The doc couldn't be put on the page.")
            }
        }
    }

    /// Puts in what someone else changed in a shared doc, leaving the cursor and undo as they are. Returns the
    /// revision that has it, or nil when something was typed here that hasn't been read yet.
    func takeTheirs(_ text: String) async -> Int? {
        guard let webView, pageReady else {
            load(text)
            return revision
        }
        let result = try? await webView.callAsyncJavaScript(
            "return window.totality.takeTheirs(text, expected)", arguments: ["text": text, "expected": pageRevision], in: nil, contentWorld: .page
        )
        guard let reply = result as? [String: Any], let now = reply["revision"] as? Int, let shown = reply["text"] as? String else { return nil }
        countedWords = nil
        revision += 1
        // Something typed straight after may have been read already, and it stays the latest.
        guard pageRevision <= now else { return revision - 1 }
        pageRevision = now
        typedRevision = max(typedRevision, now)
        latestText = shown
        return revision
    }

    /// Gets anything typed since the last pause. Called before saving when the screen is going away.
    func flush() async {
        guard typedRevision > pageRevision else { return }
        _ = await currentMarkdown()
    }

    /// Explicit sends must read the live page even if the last change notification is still in flight.
    func currentMarkdown() async -> String? {
        guard let webView, pageReady else { return nil }
        guard let result = try? await webView.callAsyncJavaScript("return window.totality.text()", arguments: [:], in: nil, contentWorld: .page),
              let reply = result as? [String: Any], let revision = reply["revision"] as? Int, let text = reply["text"] as? String,
              text.utf8.count <= WritingMessage.maxText
        else { return nil }
        accept(text, revision: revision)
        return pageRevision >= typedRevision ? latestText : nil
    }

    /// Puts the cursor in the page, ready to type.
    func focus() {
        guard let webView, pageReady else { return }
        #if os(iOS)
        webView.becomeFirstResponder()
        #endif
        Task { _ = try? await webView.callAsyncJavaScript("window.totality.focus()", arguments: [:], in: nil, contentWorld: .page) }
    }

    /// Puts the cursor in the page as soon as it can be typed in. Nothing can be typed before then.
    func focusWhenReady() {
        if phase == .ready { focus() } else { wantsFocus = true }
    }

    /// How a mention is written in a doc. A person goes in as a link too, since in a doc a bare `@priya` is
    /// a citation key.
    nonisolated static func docText(_ mention: Mention) -> String {
        if case .person(let handle) = mention { return "@[\(handle)](totality:person/\(handle))" }
        // A backslash in the words would escape the closing bracket in Markdown, so it goes.
        let token = mention.token
        guard let end = token.range(of: "](totality:") else { return token }
        var words = token[token.index(token.startIndex, offsetBy: 2)..<end.lowerBound].replacingOccurrences(of: "\\", with: "")
        // A leading "^" would make it a footnote, and a "|" would split a table cell.
        while words.hasPrefix("^") { words.removeFirst() }
        words = words.replacingOccurrences(of: "|", with: "/")
        // An "@" in the words would read as a citation key and reach the bibliography; "＠" reads the same.
        words = words.replacingOccurrences(of: "@", with: "＠")
        // A backtick would start code for the rest of the line.
        words = words.replacingOccurrences(of: "`", with: "'")
        return "@[" + (words.isEmpty ? "…" : words) + token[end.lowerBound...]
    }

    /// Puts a picked mention where the "@" was typed.
    func insertMention(_ picked: Mention) {
        let place = mention
        guard place.active else { return }
        mention = WritingSlashState()
        run("mention", ["from": place.from, "to": place.to, "query": place.query, "text": Self.docText(picked)])
    }

    // MARK: Synced blocks

    /// What each source in the doc says now, for its card: name, text and state.
    func useSyncedBlocks(_ blocks: [String: SyncedBlockInfo]) {
        let value: [String: [String: String]] = blocks.mapValues { info in
            let state = switch info.state {
            case .ready: "ready"
            case .deleted: "deleted"
            case .unavailable: "unavailable"
            }
            return ["name": info.name, "text": info.text, "state": state]
        }
        run("syncedInfo", value)
    }

    /// The selected text and where it is, unless nothing is selected or it touches a synced block.
    func selection() async -> (from: Int, to: Int, text: String)? {
        guard let reply = await call("selection") as? [String: Any], let from = reply["from"] as? Int,
              let to = reply["to"] as? Int, let text = reply["text"] as? String else { return nil }
        return (from, to, text)
    }

    /// Puts a reference to `room` in place of `from`–`to` if that text is still `expected`, or at the cursor.
    func placeSynced(_ room: String, from: Int? = nil, to: Int? = nil, expected: String? = nil) async -> Bool {
        var argument: [String: Any] = ["room": room]
        if let from, let to { argument["from"] = from; argument["to"] = to }
        if let expected { argument["expected"] = expected }
        return await call("placeSynced", argument) as? Bool ?? false
    }

    /// Swaps the `index`th reference to `room` for plain text, or removes it when the text is empty.
    func replaceSynced(_ room: String, index: Int, with text: String) async -> Bool {
        await call("replaceSynced", ["room": room, "index": index, "text": text]) as? Bool ?? false
    }

    func showMarks(_ spans: [WritingMarkSpan]) {
        marks = spans
        run("marks", spans.map(\.argument))
    }

    func offer(_ actions: [BookAction], pick: @escaping (BookAction) -> Void) {
        passages = (actions, pick)
        #if os(iOS)
        (webView as? WritingWebView)?.passages = passages
        #endif
    }

    func run(_ command: String, _ argument: Any? = nil) {
        Task { _ = await call(command, argument) }
    }

    /// Runs a command and returns what the page answers. Nil if the page isn't there.
    @discardableResult
    func call(_ command: String, _ argument: Any? = nil) async -> Any? {
        guard let webView, pageReady else { return nil }
        let arguments: [String: Any] = ["name": command, "argument": argument ?? NSNull()]
        return try? await webView.callAsyncJavaScript("return window.totality.command(name, argument)", arguments: arguments, in: nil, contentWorld: .page)
    }

    func exportDocument(_ markdown: String, title: String) async -> ExportDocument? {
        guard let reply = await call("exportDoc", markdown) else { return nil }
        return ExportDocument(page: reply, title: title)
    }

    /// Use the same isolated writing page for an export when the doc isn't open in the editor.
    static func exportDocument(_ markdown: String, title: String, references: Data) async throws -> ExportDocument {
        let editor = WritingEditorController()
        editor.load("", library: references)
        await editor.start()
        _ = try await waited(for: { editor.phase != .starting })
        try Task.checkCancellation()
        guard editor.phase == .ready, let document = await editor.exportDocument(markdown, title: title) else {
            throw ReaderError.notReadable
        }
        return document
    }

    /// The person's references, as CSL JSON, for citations and the bibliography.
    func useLibrary(_ library: Data) {
        guard library != lastLibraryData else { return }
        lastLibraryData = library
        let items = Self.items(library)
        options["library"] = items
        run("library", items)
    }

    /// Only a JSON list goes to the page, so a damaged library can't become anything else there.
    private static func items(_ library: Data) -> [Any] {
        (try? JSONSerialization.jsonObject(with: library)) as? [Any] ?? []
    }

    /// Every doc's title, so links that lead nowhere yet read differently.
    func useDocs(_ titles: [String]) {
        guard options["docs"] as? [String] != titles else { return }
        options["docs"] = titles
        run("docs", titles)
    }

    private static func photoURLs(_ photos: [NotePhoto]) -> [String: String] {
        Dictionary(photos.map { ($0.address, $0.imageURL) }, uniquingKeysWith: { first, _ in first })
    }

    /// Replaces the selection captured in the page when the chooser opened, as one undoable edit.
    func insertPhotos(_ photos: [NotePhoto]) async -> Bool {
        let urls = Self.photoURLs(photos)
        let arguments: [String: Any] = ["markdown": photos.map(\.markdown).joined(separator: "\n\n"), "photos": urls]
        guard let reply = await call("insertPhotos", arguments) as? [String: Any],
              let revision = reply["revision"] as? Int, let text = reply["text"] as? String
        else { return false }
        options["photos"] = (options["photos"] as? [String: String] ?? [:]).merging(urls) { _, new in new }
        accept(text, revision: revision)
        return true
    }

    func usePhotos(_ photos: [NotePhoto]) {
        let urls = Self.photoURLs(photos)
        options["photos"] = urls
        run("photos", urls)
    }

    func apply(_ settings: WritingSettings) {
        guard settings != self.settings else { return }
        self.settings = settings
        options["settings"] = settings.dictionary
        run("settings", settings.dictionary)
    }

    /// Executes a `/` slash command, replacing the `/query` trigger if active.
    func runSlash(_ command: WritingSlashCommand) {
        let currentSlash = slash
        slash = WritingSlashState()
        let from = currentSlash.active ? currentSlash.from : 0
        let to = currentSlash.active ? currentSlash.to : 0
        run("slashCommand", ["id": command.jsID, "from": from, "to": to])
    }

    func dismissSlash() {
        slash = WritingSlashState()
    }

    // MARK: Find

    func find(_ query: String, replacement: String = "", caseSensitive: Bool = false, wholeWord: Bool = false) async {
        let options: [String: Any] = ["query": query, "replace": replacement, "caseSensitive": caseSensitive, "wholeWord": wholeWord]
        updateMatches(await call("find", options))
    }

    func findStep(_ command: String) async {
        updateMatches(await call(command))
    }

    func closeFind() {
        matches = WritingMatches()
        run("closeFind")
    }

    private func updateMatches(_ reply: Any?) {
        if let values = reply as? [String: Any] { matches = WritingMatches(values) }
    }

    private func accept(_ text: String, revision: Int) {
        guard revision >= pageRevision else { return }
        pageRevision = revision
        typedRevision = max(typedRevision, revision)
        guard text != latestText else { return }
        latestText = text
        self.revision += 1
    }

    func receive(_ message: WritingMessage) {
        switch message {
        case .ready:
            WritingTiming.mark("page")
            readinessDeadline?.cancel()
            readinessDeadline = nil
            pageReady = true
            sendLoad()
        case .changed(let revision):
            typedRevision = max(typedRevision, revision)
        case .text(let revision, let text):
            accept(text, revision: revision)
        case .format(let state):
            if state != format { format = state }
        case .link(let address):
            linkRequest = address
        case .open(let url):
            onOpen?(url)
        case .stats(let counts):
            if let before = countedWords, counts.words > before { onWordsWritten?(counts.words - before) }
            countedWords = counts.words
            if counts != stats { stats = counts }
        case .outline(let headings, let labels, let style):
            if headings != outline { outline = headings }
            if labels != self.labels { self.labels = labels }
            if style != self.style { self.style = style }
        case .find:
            findRequests += 1
        case .matches(let found):
            matches = found
        case .wiki(let target, let heading):
            onWikiLink?(target, heading)
        case .tag(let tag):
            onTag?(tag)
        case .mark(let id):
            onMark?(id)
        case .synced(let room, let index):
            onSynced?(room, index)
        case .syncedRooms(let rooms):
            if rooms != syncedRooms { syncedRooms = rooms }
        case .place(let cursor, let scroll):
            onPlace?(cursor, scroll)
        case .slash(let state):
            if state != slash { slash = state }
        case .mention(let state):
            if state != mention { mention = state }
        }
    }

    /// Tries again after the page failed to start.
    func retry() async {
        webView = nil
        phase = .starting
        await start()
    }
}

extension WritingEditorController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let allowed = WritingPage.allows(
            url: action.request.url, isMainFrame: action.targetFrame?.isMainFrame ?? false,
            isLinkTap: action.navigationType == .linkActivated, expectingLoad: expectingLoad
        )
        if allowed { expectingLoad = false }
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        pageNavigationFailed(webView, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        pageNavigationFailed(webView, error: error)
    }

    private func pageNavigationFailed(_ view: WKWebView, error: any Error) {
        guard view === webView, !pageReady, (error as? URLError)?.code != .cancelled else { return }
        readinessDeadline?.cancel()
        readinessDeadline = nil
        phase = .failed("The editor couldn’t finish opening. Your document is still saved.")
    }

    /// No new windows, ever.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    /// The page's process can be ended by the system. What was last sent is put back, so at most the
    /// last pause's worth of typing is lost, and only if it hadn't been sent yet.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { [weak self, weak webView] in
            guard let resources = await WritingPage.bundledResources.value,
                  let self, let webView, self.webView === webView else { return }
            self.loadPage(webView, resources: resources)
        }
    }
}

/// Holds the controller weakly, because the web view's content controller holds its handler strongly.
/// It hands the page its fonts before saying it's ready, whether or not a doc is waiting for it yet.
final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var controller: WritingEditorController?
    weak var view: WKWebView?
    private(set) var isReady = false
    /// The look the page was made with.
    var isDark = false

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the page itself speaks: not a frame inside it, and not some other web view.
        guard let view, message.frameInfo.isMainFrame, message.webView === view,
              let parsed = WritingMessage.parse(message.body)
        else { return }
        guard case .ready = parsed else {
            if controller?.webView === view { controller?.receive(parsed) }
            return
        }
        isReady = false
        #if DEBUG
        view.evaluateJavaScript("""
            (() => {
                const start = performance.getEntriesByName('tl-start')[0].startTime;
                const end = performance.getEntriesByName('tl-end')[0].startTime;
                return [start, end - start, performance.now() - end].map(Math.round).join('/');
            })()
            """) { value, _ in
            WritingTiming.mark("page before script/script/bridge wait ms \(value as? String ?? "unknown")")
        }
        #endif
        Task { [weak self, weak view] in
            guard let view else { return }
            WritingTiming.mark("font loading started")
            await WritingPage.loadFonts(view)
            guard let self else { return }
            self.isReady = true
            WritingTiming.mark("fonts")
            if self.controller?.webView === view { self.controller?.receive(.ready) }
        }
    }
}

/// One writing page made ahead of time, once the Reader has been opened, so a doc doesn't wait for one. A
/// page is handed out once and never comes back, so no doc, photo or undo step can pass from one to the next,
/// or from one account to another.
@MainActor
final class WritingPagePool: NSObject, WKNavigationDelegate {
    static let shared = WritingPagePool()

    private var spare: (view: WritingWebView, relay: MessageRelay)?
    /// The Reader has been opened, and nothing has asked for the page to be let go since.
    private var wanted = false
    private var warming = false
    private var observing = false
    /// The pages on their way to a doc. None is made ahead while one is.
    private let editors = NSHashTable<WritingEditorController>.weakObjects()

    func opening(_ editor: WritingEditorController) { editors.add(editor) }

    var hasSpare: Bool { spare != nil }
    var spareView: WKWebView? { spare?.view }

    static func page(rules: WKContentRuleList) -> (view: WritingWebView, relay: MessageRelay) {
        let relay = MessageRelay()
        let view = WritingWebView(frame: .zero, configuration: WritingPage.configuration(rules: rules, handler: relay))
        relay.view = view
        relay.isDark = ThemeStore.shared.isDark
        return (view, relay)
    }

    func warm() async {
        wanted = true
        #if os(iOS)
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { WritingPagePool.shared.empty() } }
        }
        #endif
        guard spare == nil, !warming, !editors.allObjects.contains(where: { $0.phase == .starting }) else { return }
        warming = true
        defer { warming = false }
        guard let resources = await WritingPage.bundledResources.value, let list = await WritingRules.shared.list(),
              wanted, spare == nil, !editors.allObjects.contains(where: { $0.phase == .starting })
        else { return }
        let made = Self.page(rules: list)
        made.view.navigationDelegate = self
        spare = made
        made.view.loadHTMLString(WritingPage.document(script: resources.script, style: resources.style), baseURL: nil)
    }

    /// Hands out the page kept ready.
    func take() -> (view: WritingWebView, relay: MessageRelay)? {
        let made = spare
        spare = nil
        return made
    }

    /// Makes another page, if one is wanted.
    func refill() async {
        if wanted { await warm() }
    }

    /// Memory is short, or someone signed out.
    func empty() {
        wanted = false
        spare = nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if spare?.view === webView { spare = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if spare?.view === webView { spare = nil }
    }
}

/// What the app tells the writing page's keeper.
public enum ReaderWritingPages {
    /// Nothing is kept ready for whoever signs in next.
    @MainActor public static func signedOut() {
        WritingPagePool.shared.empty()
    }
}

#if os(iOS)
final class WritingWebView: WKWebView {
    var privateJournal = false
    var passages: (actions: [BookAction], pick: (BookAction) -> Void)?

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        if let passages, builder.system == .context {
            let ours = passages.actions.map { action in
                UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { _ in passages.pick(action) }
            }
            builder.insertChild(UIMenu(options: .displayInline, children: ours), atStartOfMenu: .root)
        }
        if privateJournal, builder.system == .context {
            builder.remove(menu: .share)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard privateJournal else { return }
        func disableDragging(_ view: UIView) {
            for case let drag as UIDragInteraction in view.interactions where drag.isEnabled {
                drag.isEnabled = false
            }
            for child in view.subviews { disableDragging(child) }
        }
        disableDragging(scrollView)
    }

    /// The app's own bar rides above the keyboard, so the system's Previous, Next and Done row stays away.
    override var inputAccessoryView: UIView? { nil }
}

struct WritingEditorView: UIViewRepresentable {
    let controller: WritingEditorController
    /// Passed in, not read from the controller, so SwiftUI updates this view when the page arrives.
    let webView: WKWebView?
    /// Read by whoever shows this view, so the page is updated when the app goes light or dark.
    var isDark = ThemeStore.shared.isDark

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        attach(to: container)
        controller.wear(isDark: isDark)
    }

    /// The web view belongs to the controller, so it lives as long as the doc is open, not as long as
    /// SwiftUI keeps this view.
    private func attach(to container: UIView) {
        guard let webView, webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }
}
#else
/// The Mac's right-click menu can fetch or open things by itself, so only editing stays.
final class WritingWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll { item in
            let name = item.identifier?.rawValue ?? ""
            return ["Open", "Download", "Reload", "Inspect", "Share"].contains { name.contains($0) }
        }
        super.willOpenMenu(menu, with: event)
    }
}

struct WritingEditorView: NSViewRepresentable {
    let controller: WritingEditorController
    /// Passed in, not read from the controller, so SwiftUI updates this view when the page arrives.
    let webView: WKWebView?
    /// Read by whoever shows this view, so the page is updated when the app goes light or dark.
    var isDark = ThemeStore.shared.isDark

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        attach(to: container)
        controller.wear(isDark: isDark)
    }

    private func attach(to container: NSView) {
        guard let webView, webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}
#endif
