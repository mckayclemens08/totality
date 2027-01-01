import SwiftUI
import TotalityCore
import TotalityUI

/// Mail's front screen. A narrow window, which is every iPhone, shows one thing at a time. A wide one
/// shows folders, the list, and the open conversation side by side.
public struct MailHomeView: View {
    /// Wide enough for three columns to each stay readable.
    private static let wideWidth = Space.s8 * 13
    private static let foldersWidth = Space.s8 * 3.5
    private static let listWidth = Space.s8 * 5.5

    @Bindable private var model: MailModel
    private let blockList: (any BlockList)?
    @State private var showingSettings = false
    private let onClose: (() -> Void)?
    private let onOpenLink: (URL) -> Void
    private let loadArticles: (() async throws -> [ArticleInboxItem])?
    private let openArticle: ((UUID, String) -> Void)?
    private let unsubscribeArticle: ((String) async throws -> Void)?
    @State private var articles: [ArticleInboxItem] = []

    @State private var opened: UUID?
    @State private var revealedMessage: MailMessageReference?
    @FocusState private var searchFocused: Bool
    @State private var emptying: [MailConversation]?
    @State private var showingFolders = false
    @State private var composing: MailComposer?
    /// Shows the account, where signing in and the recovery key live.
    private let onOpenAccount: (() -> Void)?

    public init(
        model: MailModel, onClose: (() -> Void)? = nil, onOpenLink: @escaping (URL) -> Void = { _ in },
        loadArticles: (() async throws -> [ArticleInboxItem])? = nil,
        openArticle: ((UUID, String) -> Void)? = nil,
        unsubscribeArticle: ((String) async throws -> Void)? = nil,
        blockList: (any BlockList)? = nil, onOpenAccount: (() -> Void)? = nil
    ) {
        self.blockList = blockList
        self.onOpenAccount = onOpenAccount
        self.model = model
        self.onClose = onClose
        self.onOpenLink = onOpenLink
        self.loadArticles = loadArticles
        self.openArticle = openArticle
        self.unsubscribeArticle = unsubscribeArticle
    }

    private var accountAction: MailStateAction? {
        onOpenAccount.map { MailStateAction(label: "Open your account", run: $0) }
    }

    public var body: some View {
        let theme = Theme.current
        GeometryReader { proxy in
            let isWide = proxy.size.width >= Self.wideWidth
            NavigationStack {
                // The header sits above the content, not over it, so one backdrop runs behind both without a seam (2026-12-02).
                VStack(spacing: 0) {
                    if !isWide { header }
                    content(isWide: isWide)
                }
                    .background(Backdrop())
                    .edgeSwipeBack(model.showsInboxControls ? onClose : { model.closeListPage() }, closesModule: model.showsInboxControls)
                    .clearsBottomBar()
                    .toolbar { if isWide { toolbar(isWide: isWide) } }
                    .navigationTitle(model.placeName)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
                    // A phone draws Mail's own header (redesign, 2026-11-17).
                    .toolbar(isWide ? .automatic : .hidden, for: .navigationBar)
                    #endif
                    .navigationDestination(item: isWide ? .constant(nil) : $opened) { id in
                        conversationPage(id, isPushed: true)
                            .clearsBottomBar()
                    }
            }
            .tint(theme.accent.color)
            .overlay(alignment: .bottom) { bottomBar }
            .motion(Motion.snappy, value: model.undo)
            .motion(Motion.snappy, value: model.notice)
        }
        .confirmsPermanentDelete($emptying, title: { "Permanently delete \($0.count) conversations?" },
                                 detail: { OutsideWording.deletingForever($0.flatMap(\.messages)) }) { rows in
            Task { await model.deleteTrashed(rows) }
        }
        #if DEBUG
        .onChange(of: model.debugDestination, initial: true) {
            guard let destination = model.debugDestination else { return }
            model.debugDestination = nil
            switch destination {
            case .read: opened = model.conversations.first?.id
            case .write: composing = model.sampleComposer()
            case .settings: showingSettings = true
            }
        }
        #endif
        .sheet(isPresented: $showingSettings) {
            MailSettingsView(model: model, shared: blockList) { showingSettings = false }
        }
        .sheet(isPresented: $showingFolders) {
            NavigationStack {
                MailFoldersView(model: model) { showingFolders = false }
                    .sheetHeader("Mailboxes", close: "Done", onClose: { showingFolders = false })
            }
            .tint(theme.accent.color)
            #if os(macOS)
            .frame(minWidth: Space.s8 * 6, minHeight: Space.s8 * 8)
            #endif
        }
        .sheet(item: $composing) { composer in
            MailComposeView(composer: composer) { composing = nil }
                #if os(macOS)
                .frame(minWidth: Space.s8 * 8, minHeight: Space.s8 * 9)
                #endif
        }
        // The app keeps Mail up to date before it's opened (`MailModule.refreshAhead`), so opening it
        // fetches nothing. Only a model that has never loaded loads here.
        .task { if model.phase == .loading(nil) { await model.refresh() } }
        .task(id: model.undo?.id) {
            guard let shown = model.undo?.id else { return }
            try? await Task.sleep(for: MailTiming.undo)
            if !Task.isCancelled { model.dismissUndo(shown) }
        }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(for: MailTiming.notice)
            if !Task.isCancelled { model.notice = nil }
        }
        .onChange(of: model.place) { opened = nil }
        .onHomeShortcut(.write, ready: model.phase == .ready) { composing = MailComposer.new(in: model) }
        .onChange(of: opened) { if opened == nil { revealedMessage = nil } }
        .onChange(of: model.requestedConversation, initial: true) { openRequested() }
        .onChange(of: model.phase) {
            openRequested()
            writeRequested()
        }
        .onChange(of: model.requestedDraftID, initial: true) { writeRequested() }
        .onChange(of: composing?.id) { if composing == nil { writeRequested() } }
        .onChange(of: model.requestedRecipients, initial: true) { writeRequested() }
        .onChange(of: model.requestedContactCopy, initial: true) { writeRequested() }
    }

    /// A new message to people another module named, such as Mail on a contact card. It's only started:
    /// it goes when the person presses Send.
    private func writeRequested() {
        guard model.phase == .ready else { return }
        if model.requestedDraftID != nil {
            guard composing == nil else { return }
            composing = model.takeRequestedDraft()
            return
        }
        if let copy = model.requestedContactCopy {
            model.requestedContactCopy = nil
            composing = MailComposer.contactCopy(copy, in: model)
            return
        }
        guard let addresses = model.requestedRecipients else { return }
        model.requestedRecipients = nil
        let composer = MailComposer.new(in: model)
        composer.draft.to = addresses.prefix(MailDraft.maxRecipients).map { address in
            MailAddress(name: model.people?.person(email: address)?.name ?? "", address: address)
        }
        composing = composer
    }

    /// A conversation tapped on the home page opens straight away, once it's in the mailbox, with a reply
    /// started when Reply was what was pressed.
    private func openRequested() {
        guard let id = model.requestedConversation, model.phase == .ready else { return }
        model.requestedConversation = nil
        revealedMessage = model.requestedMessage
        model.requestedMessage = nil
        let reply = model.requestedReply == id
        model.requestedReply = nil
        guard let conversation = model.mailbox.conversation(id, in: model.place) else {
            model.notice = "This conversation is no longer here."
            return
        }
        opened = id
        // Reply on the home page starts the reply here. It goes only when the person presses Send.
        if reply { composing = .reply(to: conversation.latest, all: false, in: model) }
    }

    @ViewBuilder private func content(isWide: Bool) -> some View {
        switch model.phase {
        case .noKey:
            MailStateView(
                systemImage: "lock.slash", title: "Mail needs your recovery key",
                detail: "Your mail is sealed, and your recovery key opens it on this device.",
                action: accountAction
            )
            .safeAreaInset(edge: .top, spacing: 0) { MailSampleNote(model: model) }
        case .failed:
            ProblemCard(
                "Your mail didn't open", systemImage: "exclamationmark.triangle",
                detail: "Totality couldn't reach your mailbox, and nothing on this device has changed."
            ) {
                HeaderPill("Try again", isProminent: true) { Task { await model.retryMailbox() } }
            }
            .statePage()
            .safeAreaInset(edge: .top, spacing: 0) { MailSampleNote(model: model) }
        case .noAccount:
            MailStateView(
                systemImage: "person.crop.circle.badge.questionmark", title: "Sign in to read your mail",
                detail: "Mail opens for the account this device's key belongs to. Sign in with that account in Account, then come back.",
                action: accountAction
            )
        case .waitingForBackup:
            MailStateView(
                systemImage: "key", title: "Mail starts once your recovery key is backed up",
                detail: "Your address can only ever have one key, so Totality waits until it's safe before giving the address out.",
                action: accountAction,
                address: model.mailbox.address
            )
        case .keyConflict:
            MailStateView(
                systemImage: "exclamationmark.lock", title: "There's a problem with your mailbox",
                detail: "Your address is already held by a different key, so mail sent to it can't open on this device. Trying again won't change that. It has to be put right on Totality's server."
            )
        // While Mail opens, its mailbox shows straight away, with a line saying what's under way.
        case .ready, .loading:
            if isWide {
                HStack(spacing: 0) {
                    MailFoldersView(model: model) {}
                        .frame(width: Self.foldersWidth)
                    list(isWide: true).frame(width: Self.listWidth)
                    Group {
                        if let opened, model.listedConversation(opened) != nil {
                            conversationPage(opened).id(opened)
                        } else {
                            MailStateView(systemImage: "envelope", title: "No conversation open")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                list(isWide: false)
            }
        }
    }

    private func list(isWide: Bool) -> some View {
        let searchAction: (() -> Void)?
        if isWide {
            searchAction = nil
        } else {
            searchAction = { startSearch() }
        }
        let mailList = MailListView(
            model: model, opened: opened, onOpen: { opened = $0.id }, onWrite: { composing = $0 },
            articles: articles, openArticle: openArticle, onRefreshArticles: refreshArticles,
            unsubscribeArticle: unsubscribe, onSearch: searchAction
        )
        return mailList
            .task(id: model.place == .inbox) {
                if model.place == .inbox { _ = await refreshArticles() }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // On phones the list places search below the refresh notice.
                if isWide {
                    SearchBox("Search mail", text: $model.query)
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s2)
                        .background(Backdrop())
                }
            }
    }

    @discardableResult
    private func refreshArticles() async -> RefreshOutcome {
        #if DEBUG
        if model.hasDebugMailbox { articles = []; return .done }
        #endif
        guard let loadArticles else { return .done }
        do {
            let items = try await loadArticles()
            if !Task.isCancelled { articles = items }
            return .done
        } catch is CancellationError {
            return .done
        } catch let error as URLError where error.code == .notConnectedToInternet {
            return .offline
        } catch {
            return .failed("Couldn’t refresh subscribed articles. Pull down to try again.")
        }
    }

    private func unsubscribe(_ handle: String) async {
        guard let unsubscribeArticle else { return }
        do {
            try await unsubscribeArticle(handle)
            articles.removeAll { $0.handle == handle }
        } catch {
            model.notice = "Couldn’t unsubscribe from these articles."
        }
    }

    private func startSearch() {
        model.searchingMail = true
        searchFocused = true
    }

    @ViewBuilder private var listMenu: some View {
        Button("Mail settings", systemImage: "gearshape") { showingSettings = true }
        Button("Mailboxes", systemImage: "tray.2") { showingFolders = true }
        if model.place != .inbox {
            Button("Inbox", systemImage: "tray") { model.place = .inbox }
        }
        if model.place == .inbox && !model.showsMailTools && articles.isEmpty {
            Button("Search mail", systemImage: "magnifyingglass", action: startSearch)
        }
        if !model.conversations.isEmpty {
            Button("Select", systemImage: "checkmark.circle") { model.beginSelecting() }
        }
        AskTotalityMenuButton(context: AIAskContext(module: .mail))
        if let onClose { Button("Home", systemImage: "house", action: onClose) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Metric.tileGap) {
            if model.isSelecting {
                PageBar(onBack: model.closeListPage) {
                    PageBarTitle(model.selectionTitle)
                } trailing: {
                    HeaderButton("Done", systemImage: "checkmark") { model.endSelecting() }
                }
            } else if model.searchingMail {
                PageBar(onBack: model.closeListPage) {
                    PageBarTitle("Search mail")
                } trailing: { EmptyView() }
                SearchBox("Search mail", text: $model.query)
                    .focused($searchFocused)
            } else if model.place == .folder(.trash), model.phase == .ready {
                PageBar(onBack: model.closeListPage) {
                    Text(model.placeName).font(Typeface.screenTitle).accessibilityAddTraits(.isHeader)
                } trailing: {
                    HeaderMenu("Trash options", systemImage: "trash") {
                        Button("Empty Trash", systemImage: "trash", role: .destructive) {
                            emptying = model.conversations
                        }.disabled(model.conversations.isEmpty)
                        Button("Search mail", systemImage: "magnifyingglass", action: startSearch)
                        Button("New message", systemImage: "square.and.pencil") { composing = .new(in: model) }
                        Menu("Accounts") {
                            Button("All accounts") { model.accountFilter = .all }
                            Button("Totality") { model.accountFilter = .totality }
                            ForEach(model.mailbox.outsideAccounts, id: \.id) { account in
                                Button(account.address) { model.accountFilter = .outside(account.id) }
                            }
                        }
                        listMenu
                    }
                }
            } else {
                HStack(spacing: Space.s2) {
                    Text(model.placeName).font(Typeface.display).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if model.phase == .ready {
                        HeaderButton("New message", systemImage: "square.and.pencil") { composing = .new(in: model) }
                        HeaderMenu("More", systemImage: "ellipsis") { listMenu }
                    } else if let onClose {
                        HeaderButton("Home", systemImage: "chevron.left", action: onClose)
                    }
                }
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Metric.tileGap)
    }

    private func conversationPage(_ id: UUID, isPushed: Bool = false) -> some View {
        MailConversationView(id: id, model: model, revealedMessage: $revealedMessage, isPushed: isPushed,
                             onOpenLink: onOpenLink, onWrite: { composing = $0 }) {
            opened = nil
            revealedMessage = nil
        }
        .id(id)
    }

    /// Each side is one item of fixed-size icons (ToolbarIcon), so the buttons sit together instead of iPhone giving
    /// each its own wide slot. Home and Mailboxes go left, as places; writing and selecting go right.
    @ToolbarContentBuilder private func toolbar(isWide: Bool) -> some ToolbarContent {
        let ready = model.phase == .ready
        if onClose != nil || (ready && !isWide) {
            ToolbarItem(placement: .cancellationAction) {
                HStack(spacing: Space.s1) {
                    if let onClose {
                        ToolbarIcon("Home", systemImage: "chevron.left", action: onClose)
                    }
                    if ready && !isWide {
                        ToolbarIcon("Mailboxes", systemImage: "tray.2.fill") { showingFolders = true }
                    }
                }
            }
        }
        if ready {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: Space.s1) {
                    ToolbarIcon("Mail settings", systemImage: "gearshape") { showingSettings = true }
                    ToolbarIcon("New message", systemImage: "square.and.pencil", isEnabled: !model.isSelecting) {
                        composing = .new(in: model)
                    }
                    if model.isSelecting {
                        Button("Done") { model.endSelecting() }
                            .font(Typeface.headline)
                    } else {
                        ToolbarIcon("Select", systemImage: "checkmark", isEnabled: !model.conversations.isEmpty) {
                            model.beginSelecting()
                        }
                    }
                }
            }
        }
    }

    /// Undo and anything short the screens have to say sit in one place, above the action bar.
    @ViewBuilder private var bottomBar: some View {
        let theme = Theme.current
        Group {
            if let notice = model.notice {
                Text(notice)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
            } else if model.heldDrafts.message != nil {
                HeldUndoBar(model.heldDrafts)
            } else if model.heldFolders.message != nil {
                HeldUndoBar(model.heldFolders)
            } else if let undo = model.undo {
                UndoBar(undo.label) { Task { await model.undoLast() } }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.bottom, Space.s8)
        .transition(Motion.isReduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}
