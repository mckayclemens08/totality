import SwiftUI
import TotalityUI
import WebKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Runs one book's pages: which chapter is showing, which page of it, and the read-along marks.
@MainActor
@Observable
final class BookPageController: NSObject {
    enum Phase: Equatable {
        case starting, ready
        case failed(String)
    }

    private(set) var phase = Phase.starting
    private(set) var webView: WKWebView?
    private(set) var chapter = 0
    private(set) var page = 1
    private(set) var pages = 1
    /// What the page itself has to read, once it's set out. Zero means nothing to show.
    private(set) var textLength: Int?
    private(set) var scripts = 0
    private(set) var alignmentCoverage = 1.0
    private(set) var supportsHighlights = true
    private(set) var highlightFailed = false
    private(set) var hasChapterMap = true
    /// Whether the pages turn to follow Listen. A swipe or scroll of the person's own stops it.
    var isFollowing = true
    var scrolls = false {
        didSet { if scrolls != oldValue { reflow() } }
    }

    /// A tap on words, with the place in Listen's text.
    @ObservationIgnored var onTap: ((Int) -> Void)?
    /// A link out of the book, after the person tapped it.
    @ObservationIgnored var onOpen: ((URL) -> Void)?
    /// Where the person is: the chapter's path, how far through it from 0 to 1, and the place in Listen's text.
    @ObservationIgnored var onPlace: ((String, Double, Int?) -> Void)?

    /// The person's highlights and notes, at their places in Listen's text.
    @ObservationIgnored var marks: [TextSpan] = [] {
        didSet { if marks != oldValue { showMarks() } }
    }

    private(set) var source: BookSource?
    @ObservationIgnored private let files = BookFiles()
    @ObservationIgnored private var rules: WritingRules
    @ObservationIgnored private var shown: ReadAlongHighlight?
    @ObservationIgnored private var openAtEnd = false
    @ObservationIgnored private var openProgress = 0.0
    @ObservationIgnored private var isSetUp = false
    @ObservationIgnored private var layoutRequest = 0

    init(rules: WritingRules? = nil) {
        self.rules = rules ?? BookPage.sharedRules
    }

    var fraction: Double { pages > 1 ? Double(page - 1) / Double(pages - 1) : 0 }
    var chapters: [BookSource.Chapter] { source?.chapters ?? [] }

    func alignmentFailure(readAlong: Bool, hasListenSentences: Bool) -> BookPage.AlignmentFailure? {
        BookPage.alignmentFailure(
            isReady: phase == .ready,
            readAlong: readAlong,
            textLength: textLength,
            hasListenSentences: hasListenSentences,
            hasChapterMap: hasChapterMap,
            coverage: alignmentCoverage,
            supportsHighlights: supportsHighlights,
            highlightFailed: highlightFailed
        )
    }

    /// Opens the book, at a chapter and how far through it when there's a place to go back to.
    func start(_ source: BookSource, at place: (chapter: Int, progress: Double)? = nil) async {
        if webView != nil {
            reload(source, at: place)
            return
        }
        guard let script = BookPage.script() else {
            phase = .failed("The book page is missing from this build.")
            return
        }
        guard let list = await rules.list() else {
            phase = .failed("The book couldn't be shut off from the internet, so it didn't open.")
            return
        }
        self.source = source
        files.source = source
        let view = BookWebView(frame: .zero, configuration: BookPage.configuration(rules: list, handler: BookRelay(self), files: files, script: script))
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = Theme.current.bg.platformColor
        view.scrollView.backgroundColor = Theme.current.bg.platformColor
        view.scrollView.contentInsetAdjustmentBehavior = .never
        #else
        view.underPageBackgroundColor = Theme.current.bg.platformColor
        view.allowsMagnification = false
        #endif
        webView = view
        reload(source, at: place)
    }

    func reload(_ source: BookSource, at place: (chapter: Int, progress: Double)? = nil) {
        self.source = source
        files.source = source
        phase = .starting
        highlightFailed = false
        if let place, source.chapters.indices.contains(place.chapter) {
            show(chapter: place.chapter, progress: place.progress)
        } else {
            show(chapter: 0)
        }
    }

    /// Opens a chapter, at its first page or its last.
    func show(chapter index: Int, atEnd: Bool = false, progress: Double = 0) {
        guard let source, source.chapters.indices.contains(index), let webView,
              let url = BookPage.url(for: source.chapters[index].path)
        else { return }
        layoutRequest += 1
        chapter = index
        openAtEnd = atEnd
        openProgress = progress
        isSetUp = false
        textLength = nil
        // What's marked stays wanted: it's marked again once the chapter is set out.
        webView.load(URLRequest(url: url))
    }

    /// Turns a page, going on to the next or last chapter at either end.
    func turn(_ by: Int) async {
        isFollowing = false
        let turned = await call("return totalityBook.turn(by)", ["by": by]) as? Bool
        if turned == false { goPast(next: by > 0) }
    }

    private func goPast(next: Bool) {
        let target = chapter + (next ? 1 : -1)
        guard chapters.indices.contains(target) else { return }
        show(chapter: target, atEnd: !next)
    }

    private func showMarks() {
        guard isSetUp else { return }
        let list = marks.map { ["start": $0.range.location, "end": NSMaxRange($0.range), "color": $0.color.rawValue] as [String: Any] }
        Task { _ = await call("totalityBook.marks(list)", ["list": list]) }
    }

    /// The words chosen on the page now.
    func selection() async -> BookSelection? {
        BookSelection.parse(await call("return totalityBook.selection()", [:]), length: source?.text.utf16.count ?? 0)
    }

    /// Marks what Listen is saying, and turns to it while following, opening its chapter if need be.
    func mark(_ highlight: ReadAlongHighlight?) {
        shown = highlight
        guard let highlight else {
            highlightFailed = false
            Task { _ = await call("totalityBook.clear()", [:]) }
            return
        }
        if isFollowing, let source, let wanted = source.chapter(at: highlight.range.lowerBound), wanted != chapter {
            show(chapter: wanted)
            return
        }
        guard isSetUp else { return }
        let currentListen = (source?.chapters.indices.contains(chapter) == true) ? source?.chapters[chapter].listen : nil
        let inChapter = currentListen?.overlaps(highlight.range) ?? false
        let arguments: [String: Any] = [
            "start": highlight.range.lowerBound, "end": highlight.range.upperBound,
            "wordStart": highlight.word?.lowerBound ?? NSNull(), "wordEnd": highlight.word?.upperBound ?? NSNull(),
            "following": isFollowing,
        ]
        Task {
            let reply = await call("return totalityBook.highlight(start, end, wordStart, wordEnd, following)", arguments)
            if let dict = reply as? [String: Any] {
                if let supported = dict["supportsHighlights"] as? Bool {
                    supportsHighlights = supported
                }
                let ok = dict["ok"] as? Bool ?? false
                if inChapter || !hasChapterMap {
                    highlightFailed = !ok
                } else {
                    highlightFailed = false
                }
            } else if let ok = reply as? Bool {
                if inChapter || !hasChapterMap {
                    highlightFailed = !ok
                } else {
                    highlightFailed = false
                }
            } else if inChapter || !hasChapterMap {
                highlightFailed = true
            }
        }
    }

    /// Sets the open chapter out again, for a new text size or a change between pages and scrolling, at the
    /// place the person was.
    func reflow() {
        guard isSetUp else { return }
        openProgress = pages > 1 ? Double(page - 1) / Double(pages - 1) : 0
        setUp(atEnd: false)
    }

    /// After a part that didn't open.
    func openAgain() {
        phase = .starting
        show(chapter: chapter)
    }

    /// The app went light or dark with the book open.
    func recolour() {
        #if os(iOS)
        webView?.backgroundColor = Theme.current.bg.platformColor
        webView?.scrollView.backgroundColor = Theme.current.bg.platformColor
        #else
        webView?.underPageBackgroundColor = Theme.current.bg.platformColor
        #endif
        reflow()
    }

    func follow() {
        isFollowing = true
        mark(shown)
    }

    private func setUp(atEnd: Bool) {
        guard let source, source.chapters.indices.contains(chapter), webView != nil else { return }
        let current = source.chapters[chapter]
        hasChapterMap = current.listen != nil
        highlightFailed = false
        layoutRequest += 1
        let request = layoutRequest
        let settings = ReadingTypography()
        var options: [String: Any] = [
            "fontRule": ReadingTypography.embeddedFaces[settings.face] ?? "",
            "face": settings.face.css,
            "mode": scrolls ? "scroll" : "paged", "scale": BookPage.textScale * settings.fontScale, "colours": BookPage.colours,
            "dark": ThemeStore.shared.isDark,
            "pad": Int(Space.s5), "atEnd": atEnd, "progress": openProgress,
        ]
        if let listen = current.listen {
            let text = source.text.utf16
            let start = text.index(text.startIndex, offsetBy: listen.lowerBound, limitedBy: text.endIndex) ?? text.endIndex
            let end = text.index(text.startIndex, offsetBy: listen.upperBound, limitedBy: text.endIndex) ?? text.endIndex
            options["listen"] = String(source.text[start..<end])
            options["base"] = listen.lowerBound
        }
        Task {
            guard request == layoutRequest else { return }
            let response = await call(BookPage.setUpCall, ["options": options, "line": settings.lineHeight])
            guard request == layoutRequest else { return }
            guard let reply = response as? [String: Any] else {
                phase = .failed("This book's pages couldn't be set out.")
                return
            }
            textLength = reply["textLength"] as? Int ?? 0
            alignmentCoverage = reply["coverage"] as? Double ?? 0
            supportsHighlights = reply["supportsHighlights"] as? Bool ?? true
            // With scripts off, WebKit leaves them out of the page, so they're counted in the file itself.
            scripts = max(reply["scripts"] as? Int ?? 0, source.scripts(in: current.path))
            update(page: reply["page"] as? Int, pages: reply["pages"] as? Int)
            openProgress = 0
            isSetUp = true
            phase = .ready
            showMarks()
            mark(shown)
        }
    }

    private func update(page: Int?, pages: Int?) {
        guard let page, let pages, pages >= 1, (1...pages).contains(page) else { return }
        self.page = page
        self.pages = pages
        guard let source, source.chapters.indices.contains(chapter) else { return }
        let current = source.chapters[chapter]
        let progress = pages > 1 ? Double(page - 1) / Double(pages - 1) : 0
        let listen = current.listen.map { $0.lowerBound + Int(Double($0.count) * progress) }
        onPlace?(current.path, progress, listen)
    }

    private func call(_ source: String, _ arguments: [String: Any]) async -> Any? {
        guard let webView else { return nil }
        return try? await webView.callAsyncJavaScript(source, arguments: arguments, in: nil, contentWorld: BookPage.world)
    }

    fileprivate func receive(_ message: BookMessage) {
        switch message {
        case .loaded:
            setUp(atEnd: openAtEnd)
        case .page(let page, let pages):
            update(page: page, pages: pages)
        case .tap(let offset):
            isFollowing = true
            onTap?(offset)
        case .scrolled:
            isFollowing = false
        case .edge(let next):
            isFollowing = false
            goPast(next: next)
        }
    }
}

extension BookPageController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let decision = BookPage.decide(
            url: action.request.url, isMainFrame: action.targetFrame?.isMainFrame ?? false,
            isLinkTap: action.navigationType == .linkActivated
        )
        switch decision {
        case .allow:
            // A link inside the book is a move to that chapter.
            if let path = BookPage.path(of: action.request.url), let index = source?.index(of: path), index != chapter {
                chapter = index
                isSetUp = false
                openAtEnd = false
            }
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .open(let url):
            decisionHandler(.cancel)
            onOpen?(url)
        }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        phase = .failed("This part of the book didn't open.")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // A cancelled load is a link that went elsewhere, not a failure.
        guard (error as? URLError)?.code != .cancelled, (error as NSError).code != 102 else { return }
        phase = .failed("This part of the book didn't open.")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        show(chapter: chapter)
    }
}

/// Holds the controller weakly, because the content controller holds its handler strongly.
private final class BookRelay: NSObject, WKScriptMessageHandler {
    weak var controller: BookPageController?

    init(_ controller: BookPageController) {
        self.controller = controller
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only our own script speaks: in its own world, in the book's main frame, in this web view.
        guard let controller, message.world == BookPage.world, message.frameInfo.isMainFrame,
              message.webView === controller.webView, let parsed = BookMessage.parse(message.body)
        else { return }
        controller.receive(parsed)
    }
}

#if os(iOS)
/// A book's pages, whose selection menu also offers Highlight, Note, Add to Tasks and Ask. Copy is the system's.
final class BookWebView: WKWebView {
    var offers: [BookAction] = []
    var onPassage: ((BookAction) -> Void)?

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, onPassage != nil, !offers.isEmpty else { return }
        let ours = offers.map { offer in
            UIAction(title: offer.title, image: UIImage(systemName: offer.symbol)) { [weak self] _ in self?.onPassage?(offer) }
        }
        builder.insertChild(UIMenu(options: .displayInline, children: ours), atStartOfMenu: .root)
    }
}

private struct BookWebViewHost: UIViewRepresentable {
    let webView: WKWebView?
    var offers: [BookAction] = []
    var onPassage: ((BookAction) -> Void)?

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = Theme.current.bg.platformColor
        attach(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        container.backgroundColor = Theme.current.bg.platformColor
        attach(to: container)
        (webView as? BookWebView)?.offers = offers
        (webView as? BookWebView)?.onPassage = onPassage
    }

    private func attach(to container: UIView) {
        guard let webView, webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }
}
#else
/// The Mac's right-click menu can fetch or open things by itself, so only copying stays.
final class BookWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll { item in
            let name = item.identifier?.rawValue ?? ""
            return ["Open", "Download", "Reload", "Inspect", "Share", "Search", "Speak"].contains { name.contains($0) }
        }
        super.willOpenMenu(menu, with: event)
    }
}

private struct BookWebViewHost: NSViewRepresentable {
    let webView: WKWebView?
    var offers: [BookAction] = []
    var onPassage: ((BookAction) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        attach(to: container)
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

/// An EPUB or HTML file on its own pages, with Listen's sentence marked on them.
struct BookPagesReader: View {
    let item: ReaderItem
    let model: ReaderModel
    let readAlong: Bool
    var onListen: (() -> Void)? = nil
    var ask: ((String) -> Void)?
    /// The page's header, with this page's own buttons put in.
    let header: (AnyView?) -> AnyView

    @State private var controller = BookPageController()
    @State private var session: MarkingSession?
    @State private var showingMarks = false
    @State private var opened: ReaderMarks.Version?
    @Environment(\.dismiss) private var dismiss
    @State private var script: ListenScript?
    @State private var text: String?
    @State private var problem: String?
    @AppStorage(BookPage.plainTextKey) private var plainText = false
    @AppStorage(BookPage.scrollKey) private var scrolls = false
    @AppStorage(ListenSkips.readHeadingsKey) private var readHeadings = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(ReadingTypography.widthKey) private var columnWidth = ReadingTypography.defaults.columnWidth
    @Binding var showingContents: Bool
    @Binding var finding: Bool
    @Binding var turnRequest: Int
    @State private var offer: ReadingPlace?
    @Environment(\.scenePhase) private var scenePhase

    private struct LoadKey: Equatable {
        let itemID: UUID
        let revision: Date
    }

    private struct ScriptKey: Equatable {
        let itemID: UUID
        let readHeadings: Bool
        let revision: Date
        let textLength: Int?
        let readAlong: Bool
    }

    private var documentRevision: Date {
        model.items.first { $0.id == item.id }?.updatedAt ?? item.updatedAt
    }

    private var scriptKey: ScriptKey {
        ScriptKey(
            itemID: item.id,
            readHeadings: readHeadings,
            revision: documentRevision,
            textLength: text?.utf16.count,
            readAlong: readAlong
        )
    }

    private var highlight: ReadAlongHighlight? {
        guard readAlong, let script, let current = model.listen.current, current.id == item.id,
              current.script.fingerprint == script.fingerprint
        else { return nil }
        return script.highlight(sentence: model.listen.sentence, spoken: model.listen.spoken)
    }

    private var chapterName: String {
        let chapters = controller.chapters
        guard chapters.indices.contains(controller.chapter) else { return "" }
        if let title = chapters[controller.chapter].title { return title }
        return chapters.count > 1 ? "Part \(controller.chapter + 1) of \(chapters.count)" : ""
    }

    var body: some View {
        let theme = Theme.current
        Group {
            if let problem {
                ReaderMessage(systemImage: "doc.questionmark", title: "This can't be shown", detail: problem)
            } else if case .failed(let reason) = controller.phase {
                VStack(spacing: Space.s3) {
                    ReaderMessage(systemImage: "exclamationmark.triangle", title: "The pages didn't open", detail: reason)
                    if controller.webView != nil {
                        HeaderPill("Try again") { controller.openAgain() }
                            .padding(.bottom, Space.s5)
                    }
                }
            } else {
                BookWebViewHost(
                    webView: controller.webView,
                    offers: offers,
                    onPassage: { action in Task { await choose(action) } }
                )
                    .frame(maxWidth: columnWidth)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if controller.phase == .starting {
                            ProgressView("Opening document")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Backdrop())
                        } else if controller.textLength == 0, controller.chapters.count == 1 {
                            ReaderMessage(
                                systemImage: "doc.text.magnifyingglass", title: "Nothing to read here",
                                detail: controller.scripts > 0
                                    ? "This page is built by scripts, which the Reader doesn't run, so there's nothing to show. Plain text in the menu shows any words the file holds."
                                    : "This file has no words in it."
                            )
                            .background(Backdrop())
                        }
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: Space.s2) {
                            if controller.scripts > 0, let length = controller.textLength, length > 0, length < 500 {
                                note("This page uses scripts, which the Reader doesn't run, so some of it may be missing.")
                            } else if readAlong, script?.sentences.isEmpty == true {
                                note("This file has no words to follow.")
                            } else if let failure = controller.alignmentFailure(
                                readAlong: readAlong,
                                hasListenSentences: script?.sentences.isEmpty == false
                            ) {
                                alignmentFallbackBanner(failure)
                            }
                            if highlight != nil, !controller.isFollowing {
                                BackToReading { controller.follow() }
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { pageBar }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .navigationTitle(item.displayTitle)
        .preference(key: ReaderSectionTitle.self, value: position)
        .pageHeader(onBack: { dismiss() }) {
            header(AnyView(HeaderButton("Marks", systemImage: "highlighter") {
                opened = nil
                showingMarks = true
            }))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { offer = await model.places?.offered(item.id) }
            }
        }
        .onChange(of: turnRequest) { old, new in Task { await controller.turn(new > old ? 1 : -1) } }
        .sheet(isPresented: $finding) {
            BookFind(text: text ?? "") { offset in
                guard let place = controller.source?.place(of: offset) else { return }
                controller.isFollowing = false
                controller.show(chapter: place.chapter, progress: place.progress)
            }
        }
        .sheet(isPresented: $showingMarks, onDismiss: openMark) {
            MarksSheet(marks: session?.marks ?? [], text: text ?? "", onOpen: { opened = $0 }, copy: { await model.markedCopy(of: item) })
        }
        .sheet(item: Binding(get: { session?.draft }, set: { session?.draft = $0 })) { draft in
            if let session {
                NoteSheet(
                    draft: draft, replies: draft.thread.map { session.marks.replies(to: $0.mark.id) } ?? [],
                    onSave: { mark in Task { await session.add(mark) } },
                    onDelete: { version in Task { await session.erase([version.revision]) } })
            }
        }
        .onChange(of: session?.marks.map(\.revision)) { placeMarks() }
        .onChange(of: highlight) { controller.mark(highlight) }
        .onChange(of: scrolls) { controller.scrolls = scrolls }
        .onChange(of: typeSize) { controller.reflow() }
        .onChange(of: columnWidth) { controller.reflow() }
        .modifier(BookTextAndContents(controller: controller, showingContents: $showingContents))
        .onChange(of: ThemeStore.shared.isDark) { controller.recolour() }
        .task(id: scriptKey) {
            guard readAlong, text != nil else {
                if !readAlong { script = nil }
                return
            }
            let built = await model.readAlongScript(of: item.id)
            guard !Task.isCancelled else { return }
            script = built
            controller.mark(highlight)
        }
        .task(id: LoadKey(itemID: item.id, revision: documentRevision)) {
            controller.scrolls = scrolls
            controller.onOpen = { url in openURL(url) }
            controller.onTap = { offset in
                guard let script else { return }
                Task { await model.listen(to: item.id, from: offset, on: script) }
            }
            do {
                let file = try await model.file(of: item.id)
                let text = try? await model.text(of: item.id)
                guard let source = BookSource(data: file, mime: item.mime, text: text) else {
                    problem = ReaderError.notReadable.message
                    return
                }
                model.listeningChapters = (item.id, source.chapters.compactMap { chapter -> (Int, String)? in
                    guard let title = chapter.title, let start = chapter.listen?.lowerBound else { return nil }
                    return (start, title)
                })
                self.text = source.text.isEmpty ? nil : source.text
                let id = item.id, model = model
                let marking = MarkingSession { await model.changeMarks(of: id, $0) }
                marking.marks = await model.marks(of: id)
                session = marking
                placeMarks()
                offer = await model.places?.offered(id)
                if offer != nil { controller.isFollowing = false }
                controller.onPlace = { path, progress, listen in
                    model.rememberBookPlace(
                        itemID: item.id,
                        chapter: path,
                        progress: progress,
                        listenOffset: listen,
                        spineIndex: source.index(of: path), bookText: source.text
                    )
                }
                await controller.start(source, at: await opening(in: source))
                // Listen is likely next, and a long book takes seconds to split. The pages show first.
                Task { await model.prepareListening(to: item.id) }
            } catch let error as ReaderError {
                problem = error.message
            } catch {
                problem = "It may have been damaged, or it may belong to another key."
            }
        }
    }

    /// Highlight and Note need words to hold on to, which a book Listen can't read doesn't give.
    private var offers: [BookAction] {
        BookAction.allCases.filter { action in
            switch action {
            case .highlight, .note: text != nil && session != nil
            case .addToTasks: model.taskMaker != nil
            case .ask: ask != nil
            }
        }
    }

    private func choose(_ action: BookAction) async {
        guard let chosen = await controller.selection() else { return }
        let held = { (kind: ReaderMark.Kind) -> ReaderMark? in
            guard let text, let range = chosen.range else { return nil }
            return ReaderMark.held(kind, over: range, in: text)
        }
        switch action {
        case .highlight:
            if let made = held(.highlight) { await session?.add(made) } else { model.notice = "These words can’t be marked." }
        case .note:
            guard let base = held(.comment) else {
                model.notice = "These words can’t be marked."
                return
            }
            session?.draft = .note(on: base)
        case .addToTasks: model.addToTasks(item, quote: chosen.words)
        case .ask: ask?(chosen.words)
        }
    }

    private func placeMarks() {
        controller.marks = TextSpan.placed(session?.marks ?? [], in: text ?? "")
    }

    /// Goes to the mark picked on the marks page, and opens it if it's a note. One whose words are gone has
    /// no place to go.
    private func openMark() {
        guard let opened else { return }
        if let text, let range = opened.mark.anchor?.locate(in: text), let place = controller.source?.place(of: range.location) {
            controller.isFollowing = false
            controller.show(chapter: place.chapter, progress: place.progress)
        }
        if opened.mark.kind == .comment { session?.draft = .reply(to: opened) }
    }

    /// Where the person stopped, or Listen's place when Read along is on and Listen got further.
    private func opening(in source: BookSource) async -> (chapter: Int, progress: Double)? {
        switch await model.opening(of: item) {
        case .spot(.book(let path, let progress)):
            if !source.text.isEmpty, let saved = await model.places?.here(item.id),
               let anchor = saved.anchor, anchor.contentHash != ReadingAnchor.hash(source.text) {
                let resolved = saved.resolve(in: source.text)
                if let relocated = source.place(of: resolved.offset) {
                    return relocated
                }
            }
            return source.index(of: path).map { ($0, progress) }
        case .spot(.doc(let scroll, let cursor)):
            guard !source.text.isEmpty else { return nil }
            let saved = await model.places?.here(item.id)
                ?? ReadingPlace(spot: .doc(scroll: scroll, cursor: cursor), at: .distantPast)
            return source.place(of: saved.resolve(in: source.text).offset)
        case .listen(let offset):
            return source.place(of: offset)
        default:
            return nil
        }
    }

    private func note(_ words: String) -> some View {
        Text(words)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textSecondary.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            .neumorphic(.raised, in: Capsule())
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s3)
    }

    private func alignmentFallbackBanner(_ failure: BookPage.AlignmentFailure) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: "text.alignleft")
                .font(Typeface.callout)
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            Text(failure.message)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HeaderPill("Text view", isProminent: true) {
                plainText = true
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .padding(.horizontal, Space.s4)
        .padding(.bottom, Space.s3)
    }

    private var position: String {
        guard let source = controller.source else { return chapterName }
        let map = BookPagination(source.chapters.map { $0.listen?.count ?? 0 })
        return "Chapter \(controller.chapter + 1) · page \(map.number(controller.chapter, controller.fraction)) of \(map.total)"
    }

    @ViewBuilder private var pageBar: some View {
        VStack(spacing: Space.s4) {
            if let offer, let source = controller.source,
               case let .book(path, progress) = offer.spot, let index = source.index(of: path),
               index > controller.chapter || (index == controller.chapter && progress > controller.fraction) {
                let map = BookPagination(source.chapters.map { $0.listen?.count ?? 0 })
                PlaceOffer(page: map.number(index, progress)) {
                    self.offer = nil
                    Task { try? await model.places?.accept(offer, for: item.id) }
                    controller.isFollowing = false
                    controller.show(chapter: index, progress: progress)
                }
            }
            BookActions(count: session?.marks.count ?? 0, listen: onListen) {
                opened = nil
                showingMarks = true
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }
}

/// Stable reference pages for reflowable books without print page labels.
/// Keep a chapter boundary even when a chapter contains only illustrations.
struct BookPagination {
    let starts: [Int]
    let total: Int
    init(_ lengths: [Int]) {
        var count = 0
        starts = lengths.map { length in
            defer { count += max(1, (length + 1199) / 1200) }
            return count + 1
        }
        total = count
    }

    func number(_ index: Int, _ fraction: Double) -> Int {
        guard starts.indices.contains(index) else { return 1 }
        let last = index + 1 < starts.count ? starts[index + 1] - 1 : total
        return starts[index] + Int((Double(last - starts[index]) * min(1, max(0, fraction))).rounded())
    }
}

struct PlaceOffer: View {
    let page: Int
    var website = false
    let go: () -> Void
    var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "iphone").accessibilityHidden(true)
            Text(website ? "You were on page \(page) on the website" : "Page \(page) on your other iPhone")
                .font(Typeface.body.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            HeaderPill("Go", action: go).accessibilityLabel("Go to page \(page)")
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg))
    }
}

struct BookActions: View {
    let count: Int
    let listen: (() -> Void)?
    let marks: () -> Void
    var body: some View {
        HStack(spacing: Space.s2) {
            if let listen { HeaderPill("Listen", systemImage: "play.fill", expands: true, action: listen) }
            HeaderPill(count == 1 ? "1 mark" : "\(count) marks", systemImage: "highlighter", expands: true, action: marks)
        }
    }
}

/// Sets the pages out again when the Text sheet changes them, and holds the contents sheet.
private struct BookTextAndContents: ViewModifier {
    let controller: BookPageController
    @Binding var showingContents: Bool
    @AppStorage(ReadingTypography.faceKey) private var face = ReadingTypography.Face.serif
    @AppStorage(ReadingTypography.fontKey) private var fontScale = ReadingTypography.defaults.fontScale
    @AppStorage(ReadingTypography.lineKey) private var lineHeight = ReadingTypography.defaults.lineHeight

    func body(content: Content) -> some View {
        content
            .onChange(of: face) { controller.reflow() }
            .onChange(of: fontScale) { controller.reflow() }
            .onChange(of: lineHeight) { controller.reflow() }
            .sheet(isPresented: $showingContents) {
                BookContentsSheet(titles: controller.chapters.map(\.title), current: controller.chapter,
                                  pages: BookPagination(controller.chapters.map { $0.listen?.count ?? 0 }).starts) { index in
                    controller.isFollowing = false
                    controller.show(chapter: index)
                }
            }
    }
}

/// The book's chapters, with the one being read in bold.
struct BookContentsSheet: View {
    let titles: [String?]
    let current: Int
    let pages: [Int]
    let open: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    /// The chapters that have a name, and the one the person is in: a part with no name belongs to the last
    /// named one before it.
    nonisolated static func rows(_ titles: [String?], current: Int) -> [(index: Int, title: String, isCurrent: Bool)] {
        let named = titles.enumerated().compactMap { index, title in title.map { (index: index, title: $0) } }
        let here = named.last { $0.index <= current }?.index
        return named.map { ($0.index, $0.title, $0.index == here) }
    }

    var body: some View {
        PageScroll {
            LazyVStack(spacing: 0) {
                if titles.allSatisfy({ $0 == nil }) { Text("No named chapters").padding(Space.s4) }
                ForEach(Self.rows(titles, current: current), id: \.index) { row in
                    Button {
                        dismiss()
                        open(row.index)
                    } label: {
                        HStack {
                            Text(row.title).font(row.isCurrent ? Typeface.body.bold() : Typeface.body.weight(.medium))
                            Spacer()
                            if pages.indices.contains(row.index) {
                                Text(String(pages[row.index])).foregroundStyle(Theme.current.textSecondary.color)
                            }
                        }
                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                            .padding(.horizontal, Space.s4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(row.isCurrent ? [.isSelected] : [])
                    if row.index != titles.lastIndex(where: { $0 != nil }) { Divider().padding(.horizontal, Space.s4) }
                }
            }
            .padding(.vertical, Space.s2)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
            .padding(Space.s4)
            .fitsSheet()
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheetHeader("Contents", onClose: { dismiss() })
        .underGrabber()
    }
}
