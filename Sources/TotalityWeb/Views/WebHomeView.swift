import SwiftUI
import TotalityCore
import TotalityUI

/// The browser: one box at the top for an address or a search, the page, and its controls.
public struct WebHomeView: View {
    let model: WebModel
    let onClose: (() -> Void)?
    /// What VoiceOver calls the back button: where it goes.
    let backTitle: String

    @State private var typed = ""
    @FocusState private var isTyping: Bool
    /// The address field was asked for. A page shows its site's name until then.
    @State private var editing = false
    @State private var showingTabs = false
    @State private var showingLibrary = false
    @State private var bookmarkToRemove: WebBookmark?
    @State private var showingSettings = false
    @State private var showingDownloads = false
    @State private var finding = false
    @State private var findText = ""
    @State private var findMissed = false
    @FocusState private var isFinding: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?
    @AppStorage(SafeSearch.key) private var safety = SafeSearch.moderate.rawValue

    public init(model: WebModel, backTitle: String = "Home", onClose: (() -> Void)? = nil) {
        self.backTitle = backTitle
        self.model = model
        self.onClose = onClose
    }

    private var tab: WebTab { model.current }
    private var page: WebPage? { tab.showing == .page ? tab.page : nil }

    public var body: some View {
        VStack(spacing: 0) {
            header
            if showsField { addressBar }
            progress
            if let page, !page.isSecure, !isTyping { notSecure }
            ZStack {
                content
                if isTyping, !suggestions.isEmpty { suggestionList }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A page has the browser's own swipe back through its history, so this is only for the rest.
            .edgeSwipeBack(page == nil ? onClose : nil)
            if let page, let url = page.leaving { leavingCard(page, url) }
            if finding { findBar }
            if model.isFromLink, let onClose {
                HeaderPill("Done", isProminent: true, expands: true, action: onClose)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
            }
            if tab.showing == .page { controls }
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
        .onChange(of: isTyping) {
            if !isTyping {
                editing = false
                showAddress()
            }
        }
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
            case .search: startTyping()
            case .bookmarks: showingLibrary = true
            case .privacy: showingSettings = true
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
            Button("Go to address") { startTyping() }.keyboardShortcut("l", modifiers: .command)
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
                TextField("Find on page", text: $findText, prompt: .prompt("Find on page"))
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
            HeaderPill("Done") {
                finding = false
                findText = ""
            }
            .keyboardShortcut(.cancelAction)
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(.horizontal, Space.s4)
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

    private static let prompt = "Search or type an address"

    private var showsField: Bool { tab.showing != .page || editing }

    private func startTyping() {
        editing = true
        isTyping = true
    }

    /// Back to the app the link or the person came from. Home is in the bar below, so it needs no button here.
    private var returns: (() -> Void)? { backTitle == "Home" ? nil : onClose }

    @ViewBuilder private var header: some View {
        switch tab.showing {
        case .start:
            HStack(spacing: Space.s2) {
                if let returns { HeaderButton(backTitle, systemImage: "chevron.left", action: returns) }
                ScreenTitle("Web")
                if model.canGoForward { HeaderButton("Forward", systemImage: "chevron.right", action: model.goForward) }
                if model.showsDownloadStatus { downloadStatus }
                tabsButton
                menu
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
        case .results:
            ModuleHeader("Search", backTitle: "Back", onBack: model.goBack) {
                if model.canGoForward { HeaderButton("Forward", systemImage: "chevron.right", action: model.goForward) }
                tabsButton
                menu
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
        case .page:
            pageHeader
        }
    }

    private var pageHeader: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            if let onClose { HeaderButton(backTitle, systemImage: "chevron.left", action: onClose) }
            if !editing, let page {
                Button(action: startTyping) {
                    VStack(spacing: 0) {
                        HStack(spacing: Space.s1) {
                            if tab.isPrivate {
                                Image(systemName: "eye.slash").font(Typeface.caption).accessibilityLabel("Private tab")
                            }
                            Text(page.siteName)
                                .font(Typeface.headline)
                                .lineLimit(1)
                                // The end of a long name is the part that says whose site it is.
                                .truncationMode(.head)
                        }
                        .foregroundStyle(theme.textPrimary.color)
                        Text(status(of: page))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Edits the address")
            } else {
                Spacer(minLength: 0)
            }
            if editing { HeaderPill("Cancel") { isTyping = false; editing = false } }
            if !editing, let url = page?.url {
                ShareMenu(link: url, onChat: chatAction(url)) { ToolbarGlyph(systemImage: "square.and.arrow.up") }
            }
            menu
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    /// One true line under the site's name. Missing protection is always said first.
    private func status(of page: WebPage) -> String {
        if !model.isBlockingOn { return "Blocking is off" }
        if !model.isBlocking(page.url) { return "Blocking off for this site" }
        // Not said of a page that's still waiting for the list.
        if page.rules == nil, page.isLoading { return "Loading" }
        if !page.blockingIsOn { return "Trackers aren't blocked" }
        if model.isFromLink { return "From a link · closes on Done" }
        if page.isLoading { return "Loading" }
        return tab.isPrivate ? "Private · trackers blocked" : "Trackers blocked"
    }

    private var tabsButton: some View {
        HeaderButton("Tabs, \(model.tabs.count) open", systemImage: "square.stack") { showingTabs = true }
    }

    private var downloadStatus: some View {
        Button {
            showingDownloads = true
        } label: {
            WebDownloadStatus(progress: model.downloadProgress)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.downloadProgress == nil ? "Downloads" : "Downloads, in progress")
    }

    private var notSecure: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: "exclamationmark.triangle")
                .font(Typeface.body)
                .foregroundStyle(theme.danger.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Not secure").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text("Others on this Wi-Fi could read what you type")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .padding(.horizontal, Space.s4)
        .padding(.bottom, Space.s2)
        .accessibilityElement(children: .combine)
    }

    /// A page asking to leave. It stays on screen, and nothing opens unless Open is tapped.
    private func leavingCard(_ page: WebPage, _ url: URL) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("This page wants to open \(WebPage.appName(for: url))")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Leave Totality?")
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
            Text(url.absoluteString)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
            HStack(spacing: Space.s2) {
                HeaderPill("Stay", expands: true) { page.leaving = nil }
                HeaderPill("Open", expands: true) {
                    page.leaving = nil
                    openURL(url)
                }
            }
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    private var addressBar: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            if tab.isPrivate {
                Image(systemName: "eye.slash")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.accent.color)
                    .accessibilityLabel("Private tab")
            } else {
                Image(systemName: "magnifyingglass")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            TextField(Self.prompt, text: $typed, prompt: .prompt(Self.prompt))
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
                    editing = false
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
                .buttonStyle(TextPress())
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, Space.s4)
        .frame(minHeight: Metric.headerButton)
        .neumorphic(.raised, in: Capsule())
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .onAppear { if editing { isTyping = true } }
        .onChange(of: isTyping) {
            if isTyping, let url = page?.url { typed = url.absoluteString }
        }
    }

    @ViewBuilder private var progress: some View {
        let theme = Theme.current
        if let page, page.isLoading || page.isWaiting {
            GeometryReader { proxy in
                Rectangle()
                    .fill(theme.accent.color)
                    // A short start while the page waits for the blocking list.
                    .frame(width: proxy.size.width * max(page.progress, 0.1))
            }
            .frame(height: Space.hairline * 2)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var content: some View {
        switch tab.showing {
        case .start:
            WebStartView(model: model, isPrivate: tab.isPrivate) { showingLibrary = true }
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
                        .overlay(alignment: .top) {
                            if page.isWaiting { LoadingCard("Web", status: "Loading").padding(Space.s4) }
                        }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control("chevron.backward", label: "Back", enabled: model.canGoBack, action: model.goBack)
            control("chevron.forward", label: "Forward", enabled: model.canGoForward, action: model.goForward)
            Spacer(minLength: 0)
            if let page {
                control(page.isLoading ? "xmark" : "arrow.clockwise", label: page.isLoading ? "Stop" : "Reload", enabled: true) {
                    if page.isLoading { page.stop() } else { page.reload() }
                }
                Spacer(minLength: 0)
            }
            if model.showsDownloadStatus {
                downloadStatus
                Spacer(minLength: 0)
            }
            control("bookmark", label: "Bookmarks and history", enabled: true) { showingLibrary = true }
            Spacer(minLength: 0)
            control("square.stack", label: "Tabs, \(model.tabs.count) open", enabled: true) { showingTabs = true }
            AskTotalityButton(context: currentAskContext)
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s4)
        .neumorphic(.raised, in: Capsule())
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s1)
    }

    private var menu: some View {
        Menu {
            if let page, let url = page.url {
                pageMenu(page, url: url)
                Divider()
            }
            Button("New private tab", systemImage: "eye.slash") { startTab(isPrivate: true) }
            Button("Bookmarks and history", systemImage: "bookmark") { showingLibrary = true }
            Button("Downloads", systemImage: "arrow.down.circle") { showingDownloads = true }
            Button("Privacy", systemImage: "lock") { showingSettings = true }
            Divider()
            Button("New tab", systemImage: "plus.square") { startTab() }
            Button("Close tab", systemImage: "xmark.square") { model.close(tab) }
        } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.body.weight(.medium))
                .foregroundStyle(Theme.current.textPrimary.color)
                .fixedIcon()
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .neumorphic(.subtle, in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }

    /// Nothing goes in a chat from a private tab or a page that didn't open.
    private func chatAction(_ url: URL) -> (() -> Void)? {
        guard page?.failure == nil, let request = WebBookmark.messageShare(for: url, isPrivate: tab.isPrivate) else { return nil }
        return { chatShare = request }
    }

    @ViewBuilder private func pageMenu(_ page: WebPage, url: URL) -> some View {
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
        if let saved = model.bookmark(for: url) {
            Button("Remove bookmark", systemImage: "bookmark.slash", role: .destructive) {
                bookmarkToRemove = saved
            }
        } else {
            Button("Add bookmark", systemImage: "bookmark") {
                Task { await model.addBookmark(title: page.title, url: url) }
            }
        }
        Section("Page") {
            Button("Find on page", systemImage: "magnifyingglass") { startFinding() }
            Button("Larger text", systemImage: "textformat.size.larger") { page.zoom(in: true) }
            Button("Smaller text", systemImage: "textformat.size.smaller") { page.zoom(in: false) }
            #if os(iOS)
            Button(page.wantsDesktopSite ? "Request mobile site" : "Request desktop site", systemImage: "desktopcomputer") {
                page.wantsDesktopSite.toggle()
                page.reload()
            }
            #endif
            Button("Print", systemImage: "printer") { page.printPage() }
            if model.isBlockingOn, let site = WebSite.key(url) {
                let isOn = model.isBlocking(url)
                Button(isOn ? "Turn off blocking here" : "Turn on blocking here", systemImage: "shield.lefthalf.filled") {
                    model.setBlocking(!isOn, for: site)
                }
            }
            Button("Open in Safari", systemImage: "safari") {
                SafariLauncher.open(url)
            }
        }
    }

    private func startTab(isPrivate: Bool = false) {
        model.newTab(isPrivate: isPrivate)
        startTyping()
    }

    private func control(_ systemImage: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        ToolbarIcon(label, systemImage: systemImage, isEnabled: enabled, action: action)
    }
}

/// What a page can ask the person: its own alerts, and whether to leave for another app.
private struct WebPageAlerts: ViewModifier {
    let page: WebPage?

    private var dialogShown: Binding<Bool> {
        Binding { page?.dialog != nil } set: { shown in
            // A page is waiting on the answer, so dismissing it can't leave it hanging.
            if !shown, let page, let dialog = page.dialog { page.answer(dialog, false) }
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(page?.dialog?.site ?? "", isPresented: dialogShown, presenting: page?.dialog) { dialog in
                WebDialogButtons(page: page, dialog: dialog)
            } message: { dialog in
                Text(dialog.message)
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
        case .permission:
            Button("Allow") { page?.answer(dialog, true) }
            Button("Don’t allow", role: .cancel) { page?.answer(dialog, false) }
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
