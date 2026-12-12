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
    private let onClose: (() -> Void)?
    private let onOpenLink: (URL) -> Void
    private let loadArticles: (() async throws -> [ArticleInboxItem])?
    private let openArticle: ((UUID, String) -> Void)?
    private let unsubscribeArticle: ((String) async throws -> Void)?
    @State private var articles: [ArticleInboxItem] = []

    @State private var opened: UUID?
    @State private var revealedMessage: MailMessageReference?
    @State private var showingFolders = false
    @State private var composing: MailComposer?
    @State private var searching = false

    /// The places a pill reaches in one press. Every other place is under Mailboxes.
    private static let pillPlaces: [MailPlace] = [.inbox, .starred, .folder(.sent), .folder(.drafts)]

    public init(
        model: MailModel, onClose: (() -> Void)? = nil, onOpenLink: @escaping (URL) -> Void = { _ in },
        loadArticles: (() async throws -> [ArticleInboxItem])? = nil,
        openArticle: ((UUID, String) -> Void)? = nil,
        unsubscribeArticle: ((String) async throws -> Void)? = nil
    ) {
        self.model = model
        self.onClose = onClose
        self.onOpenLink = onOpenLink
        self.loadArticles = loadArticles
        self.openArticle = openArticle
        self.unsubscribeArticle = unsubscribeArticle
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
                    .edgeSwipeBack(onClose)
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
                    }
            }
            .tint(theme.accent.color)
            .overlay(alignment: .bottom) { bottomBar }
            .motion(Motion.snappy, value: model.undo)
            .motion(Motion.snappy, value: model.notice)
        }
        .sheet(isPresented: $showingFolders) {
            NavigationStack {
                MailFoldersView(model: model) { showingFolders = false }
                    .navigationTitle("Mailboxes")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingFolders = false }
                        }
                    }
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
        .onChange(of: opened) { if opened == nil { revealedMessage = nil } }
        .onChange(of: model.requestedConversation, initial: true) { openRequested() }
        .onChange(of: model.phase) {
            openRequested()
            writeRequested()
        }
        .onChange(of: model.requestedRecipients, initial: true) { writeRequested() }
        .onChange(of: model.requestedContactCopy, initial: true) { writeRequested() }
    }

    /// A new message to people another module named, such as Mail on a contact card. It's only started:
    /// it goes when the person presses Send.
    private func writeRequested() {
        guard model.phase == .ready else { return }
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
                systemImage: "lock.slash", title: "Your key isn't on this device",
                detail: "Mail is sealed with a key made from your content key, so it can't open here yet. Add your recovery key in Account, then come back."
            )
            .overlay(alignment: .top) { MailSampleNote(model: model) }
        case .failed:
            ProblemCard(
                "Your mail didn't open", systemImage: "exclamationmark.triangle",
                detail: "Totality couldn't reach your mailbox, and nothing on this device has changed."
            ) {
                HeaderPill("Try again", isProminent: true) { Task { await model.refresh() } }
            }
            .padding(Space.s4)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .top) { MailSampleNote(model: model) }
        case .noAccount:
            MailStateView(
                systemImage: "person.crop.circle.badge.questionmark", title: "Sign in to read your mail",
                detail: "Mail opens for the account this device's key belongs to. Sign in with that account in Account, then come back."
            )
        case .waitingForBackup:
            MailStateView(
                systemImage: "key", title: "Mail starts once your recovery key is set up",
                detail: "Your address can only ever have one key, so Totality waits until this device's key is backed up before giving it out. Set up your recovery key in Account, and mail starts arriving here.",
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
                        if let opened, model.mailbox.conversation(opened, in: model.place) != nil {
                            conversationPage(opened).id(opened)
                        } else {
                            MailStateView(systemImage: "envelope", title: "No conversation open", detail: "Pick one from the list to read it here.")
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
        MailListView(model: model, opened: opened, onOpen: { opened = $0.id }, onWrite: { composing = $0 },
                     articles: articles, openArticle: openArticle, onRefreshArticles: refreshArticles,
                     unsubscribeArticle: unsubscribe)
            .task(id: model.place == .inbox) { if model.place == .inbox { await refreshArticles() } }
            .safeAreaInset(edge: .top, spacing: 0) {
                // On a phone the search box is under the header's search button.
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

    /// A phone's header, as on the glass canvas: back, "Mail" in the middle, and Compose, with the
    /// mailbox's other controls under More. The pills under it say which place is showing.
    private var header: some View {
        let ready = model.phase == .ready
        return VStack(alignment: .leading, spacing: Space.s3) {
            ModuleHeader("Mail", onBack: onClose) {
                if ready {
                    if model.isSelecting {
                        HeaderPill("Done", isProminent: true) { model.endSelecting() }
                    } else {
                        HeaderMenu("More", systemImage: "ellipsis") {
                            Button("Mailboxes", systemImage: "tray.2") { showingFolders = true }
                            Button(searching ? "Close search" : "Search", systemImage: "magnifyingglass") {
                                withMotion(Motion.snappy) {
                                    if searching { model.query = "" }
                                    searching.toggle()
                                }
                            }
                            if !model.conversations.isEmpty {
                                Button("Select", systemImage: "checkmark.circle") { model.beginSelecting() }
                            }
                            AskTotalityMenuButton(context: AIAskContext(module: .mail))
                        }
                        HeaderButton("New message", systemImage: "square.and.pencil") { composing = .new(in: model) }
                    }
                }
            }
            if ready {
                if searching || !model.query.isEmpty {
                    SearchBox("Search mail", text: $model.query)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        ForEach(pills, id: \.self) { place in
                            FilterPill(model.mailbox.name(of: place), isSelected: model.place == place) {
                                withMotion(Motion.snappy) { model.place = place }
                            }
                        }
                    }
                    .padding(Space.s2)
                }
                .padding(.horizontal, -Space.s2)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    /// The pill places, plus the place showing if it was picked from Mailboxes, so the screen always says
    /// where it is.
    private var pills: [MailPlace] {
        Self.pillPlaces.contains(model.place) ? Self.pillPlaces : Self.pillPlaces + [model.place]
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
                HStack(spacing: Space.s3) {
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
                HStack(spacing: Space.s3) {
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
            } else if let undo = model.undo {
                HStack(spacing: Space.s3) {
                    Text(undo.label)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Button("Undo") { Task { await model.undoLast() } }
                        .font(Typeface.callout)
                        .foregroundStyle(theme.accent.color)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .neumorphic(.raised, in: Capsule())
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.bottom, Space.s8)
        .transition(Motion.isReduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}
