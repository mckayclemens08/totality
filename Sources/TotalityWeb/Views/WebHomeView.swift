import SwiftUI
import TotalityCore
import TotalityUI

/// The browser: one box at the top for an address or a search, the page, and its controls.
public struct WebHomeView: View {
    let model: WebModel
    let onClose: (() -> Void)?

    @State private var typed = ""
    @FocusState private var isTyping: Bool
    @State private var showingTabs = false
    @State private var showingLibrary = false
    @State private var bookmarkToRemove: WebBookmark?
    @State private var showingSettings = false
    @State private var showingDownloads = false
    @State private var finding = false
    @State private var findText = ""
    @State private var findMissed = false
    @FocusState private var isFinding: Bool
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?
    @AppStorage(SafeSearch.key) private var safety = SafeSearch.moderate.rawValue

    public init(model: WebModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    private var tab: WebTab { model.current }
    private var page: WebPage? { tab.showing == .page ? tab.page : nil }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            addressBar
            progress
            ZStack {
                content
                if isTyping, !suggestions.isEmpty { suggestionList }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A page has the browser's own swipe back through its history, so this is only for the rest.
            .edgeSwipeBack(page == nil ? onClose : nil)
            if finding { findBar }
            controls
        }
        .background(Backdrop())
        .background(shortcuts)
        .overlay(alignment: .bottom) { noticeBar }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { model.notice = nil }
        }
        .onChange(of: findText) { Task { await find() } }
        .onChange(of: page?.url) { finding = false }
        .onChange(of: tab.id) { showAddress() }
        .onChange(of: page?.url) { showAddress() }
        .onChange(of: tab.showing) { showAddress() }
        .onChange(of: isTyping) { if !isTyping { showAddress() } }
        .onChange(of: safety) { model.safety = SafeSearch(rawValue: safety) ?? .moderate }
        .onAppear {
            model.safety = SafeSearch(rawValue: safety) ?? .moderate
            showAddress()
        }
        .modifier(WebPageAlerts(page: page))
        .confirmationDialog(
            bookmarkToRemove.map { "Remove bookmark “\($0.displayTitle)”?" } ?? "",
            isPresented: Binding(
                get: { bookmarkToRemove != nil },
                set: { if !$0 { bookmarkToRemove = nil } }
            ),
            titleVisibility: .visible,
            presenting: bookmarkToRemove
        ) { bookmark in
            Button("Remove bookmark", role: .destructive) { Task { await model.remove(bookmark) } }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: model.requestedPanel) {
            switch model.requestedPanel {
            case .tabs: showingTabs = true
            case .downloads: showingDownloads = true
            case .search: isTyping = true
            case nil: return
            }
            model.requestedPanel = nil
        }
        .sheet(isPresented: $showingTabs) { WebTabsView(model: model) { showingTabs = false } }
        .sheet(isPresented: $showingLibrary) { WebLibraryView(model: model) { showingLibrary = false } }
        .sheet(isPresented: $showingSettings) { WebSettingsView(model: model) { showingSettings = false } }
        .sheet(isPresented: $showingDownloads) { WebDownloadsView(model: model) { showingDownloads = false } }
        .chatShareSheet(item: $chatShare)
    }

    /// The Mac's usual keys, in one place. A keyboard on an iPhone gets them too.
    private var shortcuts: some View {
        ZStack {
            Button("New tab") { startTab() }.keyboardShortcut("t", modifiers: .command)
            Button("New private tab") { startTab(isPrivate: true) }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Close tab") { model.close(tab) }.keyboardShortcut("w", modifiers: .command)
            Button("Go to address") { isTyping = true }.keyboardShortcut("l", modifiers: .command)
            Button("Reload") { page?.reload() }.keyboardShortcut("r", modifiers: .command)
            Button("Find on page") { startFinding() }.keyboardShortcut("f", modifiers: .command)
            Button("Back", action: model.goBack).keyboardShortcut("[", modifiers: .command)
            Button("Forward", action: model.goForward).keyboardShortcut("]", modifiers: .command)
            Button("Bookmarks and history") { showingLibrary = true }.keyboardShortcut("y", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var noticeBar: some View {
        let theme = Theme.current
        if let notice = model.notice {
            Text(notice)
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .neumorphic(.raised, in: Capsule())
                .padding(.bottom, Space.s8)
        }
    }

    private func startFinding() {
        guard let page else { return }
        #if os(iOS)
        page.showFindBar()
        #else
        finding = true
        isFinding = true
        #endif
    }

    private func find(backwards: Bool = false) async {
        guard let page, !findText.isEmpty else {
            findMissed = false
            return
        }
        findMissed = await !page.find(findText, backwards: backwards)
    }

    private var findBar: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                TextField("Find on page", text: $findText)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($isFinding)
                    .onSubmit { Task { await find() } }
                if findMissed {
                    Text("No matches")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .raisedField()
            control("chevron.up", label: "Previous match", enabled: !findText.isEmpty) { Task { await find(backwards: true) } }
            control("chevron.down", label: "Next match", enabled: !findText.isEmpty) { Task { await find() } }
            Button("Done") {
                finding = false
                findText = ""
            }
            .font(Typeface.callout)
            .foregroundStyle(theme.accent.color)
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s1)
    }

    /// The site's name, until the box is tapped, when it's the whole address to edit.
    private func showAddress() {
        guard !isTyping else { return }
        switch tab.showing {
        case .start: typed = ""
        case .results: typed = tab.search.query
        case .page: typed = page?.url?.host()?.replacing(/^www\./, with: "") ?? ""
        }
    }

    private var suggestions: [WebSuggestion] {
        model.suggestions(for: typed)
    }

    private var suggestionList: some View {
        let theme = Theme.current
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions) { suggestion in
                    Button {
                        isTyping = false
                        model.open(suggestion.url)
                    } label: {
                        HStack(spacing: Space.s3) {
                            Image(systemName: suggestion.isBookmark ? "bookmark" : "clock")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(suggestion.title)
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(1)
                                Text(suggestion.url.host() ?? "")
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(Backdrop())
    }

    private var currentAskContext: AIAskContext {
        if let page { return pageAskContext(page) }
        return AIAskContext(module: .web)
    }

    private func pageAskContext(_ page: WebPage) -> AIAskContext {
        AIAskContext(id: page.askID.uuidString, module: .web, isEphemeral: tab.isPrivate)
    }

    private static let prompt = "Search or enter a URL"

    private var addressBar: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            if let onClose {
                HeaderButton("Home", systemImage: "chevron.left", action: onClose)
            }
            HStack(spacing: Space.s2) {
                if tab.isPrivate {
                    Image(systemName: "eye.slash")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.accent.color)
                        .accessibilityLabel("Private tab")
                }
                if let page, !page.isSecure {
                    Label("Not secure", systemImage: "lock.open")
                        .labelStyle(.iconOnly)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Not secure")
                }
                if page == nil && !tab.isPrivate {
                    Image(systemName: "magnifyingglass")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
                TextField(Self.prompt, text: $typed)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    #endif
                    .focused($isTyping)
                    .onSubmit {
                        model.submit(typed)
                        isTyping = false
                    }
                    .accessibilityLabel(Self.prompt)
                    #if os(iOS)
                    // What's there is selected, so typing replaces it as it does in any browser.
                    .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                        guard let field = note.object as? UITextField, field.placeholder == Self.prompt else { return }
                        Task { @MainActor in field.selectAll(nil) }
                    }
                    #endif
                if isTyping, !typed.isEmpty {
                    Button {
                        typed = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                } else if let page {
                    Button {
                        if page.isLoading { page.stop() } else { page.reload() }
                    } label: {
                        Image(systemName: page.isLoading ? "xmark" : "arrow.clockwise")
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.isLoading ? "Stop" : "Reload")
                }
            }
            .padding(.horizontal, Space.s3)
            .frame(minHeight: Metric.headerButton)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            AskTotalityButton(context: currentAskContext)
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .onChange(of: isTyping) {
            if isTyping, let url = page?.url { typed = url.absoluteString }
        }
    }

    @ViewBuilder private var progress: some View {
        let theme = Theme.current
        if let page, page.isLoading {
            GeometryReader { proxy in
                Rectangle()
                    .fill(theme.accent.color)
                    .frame(width: proxy.size.width * page.progress)
            }
            .frame(height: Space.hairline * 2)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        switch tab.showing {
        case .start:
            WebStartView(model: model, isPrivate: tab.isPrivate)
        case .results:
            WebResultsView(model: model, tab: tab)
        case .page:
            if let page {
                if let failure = page.failure {
                    WebMessage(
                        systemImage: failure == .insecure ? "lock.slash" : "exclamationmark.triangle",
                        title: failure.title, detail: failure.detail, isProblem: true,
                        action: failure.canRetry ? WebMessageAction(label: "Try again") { page.reload() } : nil
                    )
                } else {
                    WebPageHost(page: page).id(page.webView.hashValue)
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control("chevron.backward", label: "Back", enabled: model.canGoBack, action: model.goBack)
            control("chevron.forward", label: "Forward", enabled: model.canGoForward, action: model.goForward)
            Spacer(minLength: 0)
            if model.showsDownloadStatus {
                Button {
                    showingDownloads = true
                } label: {
                    WebDownloadStatus(progress: model.downloadProgress)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.downloadProgress == nil ? "Downloads" : "Downloads, in progress")
                Spacer(minLength: 0)
            }
            if let url = page?.url {
                ShareLink(item: url) {
                    ToolbarGlyph(systemImage: "square.and.arrow.up.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
                Spacer(minLength: 0)
            }
            control("book.fill", label: "Bookmarks and history", enabled: true) { showingLibrary = true }
            Spacer(minLength: 0)
            Button {
                showingTabs = true
            } label: {
                ToolbarGlyph(systemImage: "\(min(model.tabs.count, 50)).square.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tabs, \(model.tabs.count) open")
            menu
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s3)
    }

    private var menu: some View {
        Menu {
            Button("New tab", systemImage: "plus.square") { startTab() }
            Button("New private tab", systemImage: "eye.slash") { startTab(isPrivate: true) }
            Button("Close tab", systemImage: "xmark.square") { model.close(tab) }
            if let page, let url = page.url {
                Divider()
                pageMenu(page, url: url)
            }
            Divider()
            Button("Downloads", systemImage: "arrow.down.circle") { showingDownloads = true }
            Button("Web settings", systemImage: "gearshape") { showingSettings = true }
        } label: {
            ToolbarGlyph(systemImage: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }

    @ViewBuilder private func pageMenu(_ page: WebPage, url: URL) -> some View {
        if chatSharePresenter != nil, page.failure == nil,
           let request = WebBookmark.messageShare(for: url, isPrivate: tab.isPrivate) {
            Button("Share to Messages…", systemImage: "bubble.left") { chatShare = request }
        }
        if let saved = model.bookmark(for: url) {
            Button("Remove bookmark", systemImage: "bookmark.slash", role: .destructive) {
                bookmarkToRemove = saved
            }
        } else {
            Button("Add bookmark", systemImage: "bookmark") {
                Task { await model.addBookmark(title: page.title, url: url) }
            }
        }
        AskTotalityMenuButton(context: pageAskContext(page))
        if model.taskMaker != nil, !model.current.isPrivate {
            Button("Add to Tasks", systemImage: "checkmark.circle") {
                Task { await model.addPageToTasks(title: page.title, url: url) }
            }
        }
        if model.canSaveToReader {
            let tabID = tab.id
            let document = page.askID
            Button("Save to Reader", systemImage: "text.book.closed") {
                Task { await model.saveToReader(in: tabID, document: document) }
            }
        }
        Button("Find on page", systemImage: "magnifyingglass") { startFinding() }
        Menu("Text size", systemImage: "textformat.size") {
            Button("Larger", systemImage: "plus") { page.zoom(in: true) }
            Button("Smaller", systemImage: "minus") { page.zoom(in: false) }
        }
        #if os(iOS)
        Button(page.wantsDesktopSite ? "Request mobile site" : "Request desktop site", systemImage: "desktopcomputer") {
            page.wantsDesktopSite.toggle()
            page.reload()
        }
        #endif
        Button("Print", systemImage: "printer") { page.printPage() }
        Button("Open in Safari", systemImage: "safari") {
            SafariLauncher.open(url)
        }
        if let site = WebSite.key(url) {
            let isOn = model.isBlocking(url)
            Button(isOn ? "Turn off blocking here" : "Turn on blocking here", systemImage: "shield.lefthalf.filled") {
                model.setBlocking(!isOn, for: site)
            }
        }
    }

    private func startTab(isPrivate: Bool = false) {
        model.newTab(isPrivate: isPrivate)
        isTyping = true
    }

    private func control(_ systemImage: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        ToolbarIcon(label, systemImage: systemImage, isEnabled: enabled, action: action)
    }
}

/// What a page can ask the person: its own alerts, and whether to leave for another app.
private struct WebPageAlerts: ViewModifier {
    let page: WebPage?

    @Environment(\.openURL) private var openURL

    private var dialogShown: Binding<Bool> {
        Binding { page?.dialog != nil } set: { shown in
            // A page is waiting on the answer, so dismissing it can't leave it hanging.
            if !shown, let page, let dialog = page.dialog { page.answer(dialog, false) }
        }
    }

    private var leavingShown: Binding<Bool> {
        Binding { page?.leaving != nil } set: { if !$0 { page?.leaving = nil } }
    }

    func body(content: Content) -> some View {
        content
            .alert(page?.dialog?.site ?? "", isPresented: dialogShown, presenting: page?.dialog) { dialog in
                WebDialogButtons(page: page, dialog: dialog)
            } message: { dialog in
                Text(dialog.message)
            }
            .alert("Open another app?", isPresented: leavingShown, presenting: page?.leaving) { url in
                Button("Open") {
                    page?.leaving = nil
                    openURL(url)
                }
                Button("Cancel", role: .cancel) { page?.leaving = nil }
            } message: { url in
                Text(url.absoluteString)
            }
    }
}

/// The buttons for a dialog a page raised.
private struct WebDialogButtons: View {
    let page: WebPage?
    let dialog: WebDialog

    @State private var text = ""

    var body: some View {
        switch dialog.kind {
        case .alert:
            Button("OK") { page?.answer(dialog, true) }
        case .confirm:
            Button("OK") { page?.answer(dialog, true) }
            Button("Cancel", role: .cancel) { page?.answer(dialog, false) }
        case .prompt(let placeholder):
            TextField(placeholder, text: $text)
            Button("OK") { page?.answer(dialog, true, text: text) }
            Button("Cancel", role: .cancel) { page?.answer(dialog, false) }
        }
    }
}
