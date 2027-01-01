import SwiftUI
import TotalityCore
import TotalityUI

/// The Ask Totality sheet / module view (issue 252).
public struct AIHomeView: View {
    @Bindable private var model: AIModel
    private let initialAbout: AIAskContext?
    private let onClose: (() -> Void)?
    private let onOpenActivitySource: ((SearchHit) -> Void)?
    private let onOpenModule: ((ModuleID) -> Void)?
    private let autoSummarize: Bool
    private let canUse: @MainActor () -> Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.askThumbnail) private var askThumbnail

    @AppStorage("ask.dismissedModelIntroduction") private var dismissedIntroduction = false
    @State private var dismissedSample = false
    private static let compactSheet = PresentationDetent.fraction(0.66)
    @State private var detent: PresentationDetent
    @State private var didSummarize = false
    @State private var conversation = UUID()
    @FocusState private var isTyping: Bool
    @State private var prompt = ""
    /// Send empties the field, which isn't the person changing their mind.
    @State private var justSent = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingAccess = false
    @State private var grantingRead = false
    @State private var showingActivity = false
    @State private var pendingActivitySource: SearchHit?
    @State private var showingModel = false
    @State private var editingProposalID: UUID?
    @State private var editedBody = ""
    @State private var dictation = AIDictation()
    /// Stays on after the first part is allowed, so the others are still one tap each.
    @State private var offeringAccess = false
    @State private var attached: [AskAttachment] = []
    @State private var attaching = false
    /// The thing the sheet was opened over, when Ask may already read it.
    @State private var aboutThing: (title: String, isPDF: Bool)?
    /// Which conversation is open; the entry screen when none is.
    @State private var open: AskOpen = .entry
    /// Words typed into a search's field, by message.
    @State private var searchEdits: [UUID: String] = [:]
    @State private var suggested: [AskSuggestion] = []
    @State private var atBottom = true
    @State private var startedAtBottom = false
    /// Brings a just-sent message all the way into view. A finger on the page stops it.
    @State private var following: Task<Void, Never>?

    /// Opened over another page, so it closes instead of going back.
    private let isSheet: Bool

    public init(model: AIModel, about: AIAskContext? = nil, autoSummarize: Bool = false,
                canUse: @escaping @MainActor () -> Bool = { true }, prompt: String = "",
                onOpenActivitySource: ((SearchHit) -> Void)? = nil, onOpenModule: ((ModuleID) -> Void)? = nil,
                isSheet: Bool = false, onClose: (() -> Void)? = nil) {
        self.model = model
        self.isSheet = isSheet
        // Words carried in from Search wait in the field; nothing is asked until the person sends them.
        _prompt = State(initialValue: String(prompt.prefix(2000)))
        _detent = State(initialValue: about == nil ? .large : Self.compactSheet)
        self.initialAbout = about
        self.onClose = onClose
        self.onOpenActivitySource = onOpenActivitySource
        self.onOpenModule = onOpenModule
        self.autoSummarize = autoSummarize
        self.canUse = canUse
    }

    private enum AskOpen: Equatable {
        case entry
        case thread(UUID?)
    }

    /// Opened about one thing, which is a conversation of its own.
    private var isScoped: Bool { initialAbout != nil || autoSummarize }
    private var showsEntry: Bool { !isScoped && open == .entry }

    private var conversationKey: UUID? {
        if isScoped { return conversation }
        if case .thread(let id) = open { return id }
        return nil
    }

    private var visibleMessages: [AIMessage] {
        #if DEBUG
        if let sample = Self.sampleThread, Self.sampleEntryProblem == nil { return sample }
        #endif
        return model.messages.filter { $0.conversationID == conversationKey }
    }

    private var startsAtTop: Bool {
        AIScroll.startsAtTop(empty: visibleMessages.isEmpty, permitPreview: isPermitSample)
    }

    /// The answer being written in this conversation.
    private var writing: AIMessage? {
        guard let partial = model.partial, partial.conversationID == conversationKey else { return nil }
        return partial
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if showsEntry, model.phase != .idle, model.phase != .loading {
                    entryPage
                } else {
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView {
                            // Lazy, so the bottom marker really leaves when the person scrolls up and new text stops pulling them down.
                            LazyVStack(alignment: .leading, spacing: Metric.tileGap) {
                                if model.phase == .idle || model.phase == .loading {
                                    loadingCard
                                } else {
                                    if let about = initialAbout {
                                        aboutChip(about)
                                        if visibleMessages.isEmpty || visibleMessages.last?.webSearch?.status == .pending {
                                            quickPromptsRow(for: about)
                                        }
                                    } else if visibleMessages.isEmpty {
                                        if model.hasAnyGrant, !offeringAccess {
                                            suggestionPills
                                        } else {
                                            emptyGrantState
                                        }
                                    }
                                    ForEach(visibleMessages + (writing.map { [$0] } ?? [])) { message in
                                        messageRow(message)
                                            .id(message.id)
                                    }
                                    if model.phase == .thinking {
                                        thinkingCard
                                    }
                                    permissionRequest
                                    // The end of the chat. The notice and tools sit under it, so following a
                                    // new answer never leaves the answer behind them.
                                    Color.clear
                                        .frame(height: Space.hairline)
                                        .id(AIScroll.bottom)
                                        .onAppear { atBottom = true }
                                        .onDisappear { atBottom = false }
                                    if !model.localModelStatus.isReady, Self.wasCutShort(visibleMessages.last) {
                                        HeaderPill("Download the model for the whole answer", systemImage: "arrow.down.circle") {
                                            Task { await model.downloadLocalModel() }
                                        }
                                    }
                                }
                                conversationTools
                            }
                            .padding(.horizontal, Space.s4)
                            .padding(.vertical, initialAbout == nil ? Space.s4 : Space.s2)
                            .frame(minHeight: geo.size.height, alignment: startsAtTop ? .top : .bottom)
                        }
                        // A chat starts at its newest message; with no messages yet the page starts at the top,
                        // so the status pill doesn't sit over the welcome card (sim walkthrough 2026-12-14).
                        .defaultScrollAnchor(startsAtTop ? .top : .bottom)
                        .bottomScrollFade()
                        .topScrollFade()
                        .onChange(of: model.missingGrant(in: conversationKey)) { _, missing in
                            // The card with its button comes after the message, so make room for all of it.
                            guard missing != nil else { return }
                            Task {
                                try? await Task.sleep(for: .milliseconds(150))
                                withMotion(Motion.snappy) { proxy.scrollTo(AIScroll.bottom, anchor: .bottom) }
                            }
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .simultaneousGesture(DragGesture(minimumDistance: Space.s2).onChanged { _ in following?.cancel() })
                        .task(id: model.requestedReview) {
                            guard !isScoped, let id = model.requestedReview,
                                  let found = model.messages.first(where: { $0.id == id }) else { return }
                            open = .thread(found.conversationID)
                            startedAtBottom = true
                            atBottom = false
                            await Task.yield()
                            guard model.requestedReview == id else { return }
                            proxy.scrollTo(id, anchor: .top)
                            model.requestedReminder = nil
                        }
                        .onAppear {
                            guard model.requestedReview == nil, !startedAtBottom, !startsAtTop else { return }
                            startedAtBottom = true
                            proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            Task {
                                try? await Task.sleep(for: .milliseconds(150))
                                guard atBottom else { return }
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            }
                        }
                        .onChange(of: visibleMessages.last?.id) {
                            guard !startsAtTop, let last = visibleMessages.last else { return }
                            if !startedAtBottom {
                                startedAtBottom = true
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                                Task {
                                    try? await Task.sleep(for: .milliseconds(150))
                                    guard atBottom else { return }
                                    proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                                }
                            } else if AIScroll.follows(atBottom: atBottom, newestIsOwn: last.role == .user) {
                                withMotion(Motion.snappy) { proxy.scrollTo(AIScroll.bottom, anchor: .bottom) }
                                // A long chat only guesses the height of rows it hasn't drawn, so one jump can stop short.
                                following?.cancel()
                                following = Task {
                                    for _ in 0..<4 {
                                        try? await Task.sleep(for: .milliseconds(200))
                                        guard !Task.isCancelled, !atBottom else { return }
                                        proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                                    }
                                }
                            }
                        }
                        .onChange(of: visibleMessages.last?.text) {
                            if atBottom, startedAtBottom {
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            }
                        }
                        // Words arrive a sentence at a time with no motion, and only someone at the end follows them.
                        .onChange(of: writing?.text) {
                            if atBottom, startedAtBottom, writing != nil {
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            }
                        }
                        // VoiceOver hears each new sentence once, the last ones when the answer is in.
                        .onChange(of: writing) { old, new in
                            let finished = old.flatMap { old in visibleMessages.last { $0.id == old.id } }
                            guard let text = (new ?? finished)?.text else { return }
                            let heard = old?.text ?? ""
                            guard text.hasPrefix(heard), text.count > heard.count else { return }
                            AccessibilityNotification.Announcement(String(text.dropFirst(heard.count))).post()
                        }
                        .onChange(of: model.phase) {
                            if !startedAtBottom, model.phase == .ready, !startsAtTop {
                                startedAtBottom = true
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            } else if atBottom, model.phase == .thinking {
                                withMotion(Motion.snappy) { proxy.scrollTo(AIScroll.bottom, anchor: .bottom) }
                            }
                        }
                    }
                }
                composerBar
                }
            }
            .clearsBottomBar()
            .hidesModuleBar(!showsEntry)
            .background { Backdrop().ignoresSafeArea() }
            .navigationBarBackButtonHidden(true)
            .sheet(isPresented: $showingAccess) {
                AIAccessView(model: model) { showingAccess = false }
            }
            .sheet(isPresented: $showingActivity, onDismiss: openPendingActivitySource) {
                activitySheet
            }
            .sheet(isPresented: $showingModel) {
                AIModelView(model: model) { showingModel = false }
            }
            #if DEBUG
            .onChange(of: model.debugOpenModel, initial: true) { _, open in
                if open {
                    model.debugOpenModel = false
                    showingModel = true
                }
            }
            #endif
            .sheet(isPresented: Binding(get: { dictation.problem != nil }, set: { if !$0 { dictation.clearProblem() } })) {
                dictationProblemSheet
            }
            .onDisappear {
                dictation.stop()
                model.dropDraft()
            }
            // About one item nothing is started early: reading it may use up one-time access.
            .onChange(of: prompt) { _, words in
                defer { justSent = false }
                if justSent, words.isEmpty { return }
                if initialAbout == nil, attached.isEmpty, scenePhase == .active { model.draftChanged(words) }
            }
            .onChange(of: scenePhase) { _, scene in
                if scene != .active { model.dropDraft() }
            }
            .onChange(of: model.requestedReminder, initial: true) {
                // A reply alert lands where everything planned is listed: Tasks' Upcoming.
                if !isScoped, let id = model.requestedFollowUp, let showUpcoming = model.onShowUpcoming {
                    model.highlightedFollowUp = id
                    // Handed over once, so opening Ask later stays in Ask.
                    model.requestedReminder = nil
                    showUpcoming()
                }
            }
            .alert("Ask Totality", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK", role: .cancel) { model.notice = nil }
            } message: {
                Text(model.notice ?? "")
            }
        }
        .modifier(AskAttach(model: model, isPresented: $attaching, attached: $attached))
        .onChange(of: attached) { model.dropDraft() }
        .modifier(AskSheetHeight(scoped: initialAbout != nil, compact: Self.compactSheet, selection: $detent))
        .edgeSwipeBack(showsEntry || isScoped ? onClose : { leaveThread() })
        .task {
            guard canUse() else { return }
            await model.load()
            guard canUse(), !Task.isCancelled else { return }
            Task { await model.prepare() }
            guard autoSummarize, !didSummarize else { return }
            didSummarize = true
            await model.summarize(initialAbout, conversationID: conversationKey)
        }
        // A reply alert or reminder can arrive while the entry screen is up.
        .task(id: ReviewKey(message: model.requestedReview, ready: model.phase == .ready)) {
            guard showsEntry, let id = model.requestedReview,
                  let found = model.messages.first(where: { $0.id == id }) else { return }
            openThread(found.conversationID)
        }
        .task(id: SuggestionKey(modules: model.grantedReadModules, ready: model.phase == .ready)) {
            #if DEBUG
            if let sample = Self.sampleSuggestions {
                suggested = sample
                return
            }
            #endif
            guard initialAbout == nil, canUse(), model.phase == .ready else { return }
            suggested = await model.suggestions()
        }
        #if DEBUG
        .task { applyDebugRoute() }
        #endif
    }

    private var header: some View {
        Group {
            if showsEntry {
                HStack(spacing: Space.s2) {
                    // Opened over another page it closes; in the bar it's a front page with no way back.
                    if isSheet, let onClose {
                        HeaderButton("Close", systemImage: "xmark", action: onClose)
                            .accessibilityIdentifier("ask.close")
                    }
                    ScreenTitle("Ask")
                    HeaderButton("Activity log", systemImage: "clock") { showingActivity = true }
                    HeaderButton("Access settings", systemImage: "gearshape") { showingAccess = true }
                }
            } else {
                ModuleHeader("Ask", backTitle: isScoped ? (isSheet ? "Close" : "Home") : "Back to Ask",
                             isSmall: initialAbout == nil, onBack: isScoped ? onClose : { leaveThread() }) {
                    HStack(spacing: Space.s2) {
                        HeaderMenu("More", systemImage: "ellipsis") {
                            if initialAbout != nil, detent != .large {
                                Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { detent = .large }
                            }
                            if let item = initialAbout, item.module == .reader {
                                Button("Save a note", systemImage: "note.text") { askAbout(item, title: "Save a note") }
                            }
                            Button("Activity log", systemImage: "clock") { showingActivity = true }
                            Button("Access settings", systemImage: "gearshape") { showingAccess = true }
                        }
                        if !isScoped {
                            HeaderButton("New thread", systemImage: "plus") { newThread() }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .headerTop()
        .padding(.bottom, Space.s2)
    }

    private var entryThreads: [AskThread] {
        #if DEBUG
        if let sample = Self.sampleEarlier { return sample }
        #endif
        return model.threads
    }

    static func needsIntroduction(status: LocalModelStatus, dismissed: Bool, hasAccess: Bool, hasHistory: Bool) -> Bool {
        guard case .notDownloaded = status else { return false }
        return !dismissed && !hasAccess && !hasHistory
    }

    private var showIntroduction: Bool {
        #if DEBUG
        if let page = Self.samplePage { return page == "ask-new" && !dismissedSample }
        #endif
        return Self.needsIntroduction(status: model.localModelStatus, dismissed: dismissedIntroduction,
                                      hasAccess: model.hasAnyAccess, hasHistory: !model.messages.isEmpty)
    }

    private func chooseModel(download: Bool) {
        #if DEBUG
        if Self.samplePage == "ask-new" { dismissedSample = true; return }
        #endif
        dismissedIntroduction = true
        if download { Task { await model.downloadLocalModel() } }
    }

    private var introduction: some View {
        let theme = Theme.current
        return VStack(spacing: Space.s4) {
            Image(systemName: "sparkles")
                .font(Typeface.title)
                .fixedIcon()
                .frame(width: Space.s8, height: Space.s8)
                .selectionWash(true, in: Circle())
                .accessibilityHidden(true)
            Text("Ask runs on this iPhone").font(Typeface.title)
            Text("Nothing you ask leaves it. It can’t read anything until you say so.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill("Get it, \(model.preferredModel.sizeLabel)", isProminent: true) { chooseModel(download: true) }
            HeaderPill("Use without it", primaryText: true) { chooseModel(download: false) }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(theme.textPrimary.color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s3)
        .itemCard()
    }

    private var hasSampleSuggestions: Bool {
        #if DEBUG
        Self.sampleSuggestions != nil
        #else
        false
        #endif
    }

    // Until access is given, offer editable starts without looking up any names or documents.
    static let starters = ["What’s my day?", "Reply to…", "Find…"]

    private var starterPills: some View {
        AskFlow {
            ForEach(Self.starters, id: \.self) { title in
                HeaderPill(title, primaryText: true) {
                    prompt = title.replacingOccurrences(of: "…", with: " ")
                    isTyping = true
                }
            }
        }
    }

    /// Ready to type, with what was asked before under it.
    private var entryPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                #if DEBUG
                if Self.sampleEntryProblem == .offline {
                    OfflineLine()
                } else if Self.sampleEntryProblem == .down && !dismissedSample {
                    FailedRefreshCard(hasSaved: !entryThreads.isEmpty) { dismissedSample = true }
                }
                #endif
                if showIntroduction { introduction }
                entryField
                if showIntroduction && !hasSampleSuggestions {
                    starterPills
                } else if hasSampleSuggestions || (model.hasAnyGrant && !offeringAccess) {
                    suggestionPills
                } else {
                    emptyGrantState
                }
                AskEarlierList(threads: entryThreads, onNew: newThread,
                               onOpen: { openThread($0.conversation) },
                               onDelete: { thread in Task { await model.deleteThread(thread.conversation) } })
                if !showIntroduction && !model.localModelStatus.isReady {
                    modelNoticeCard
                }
                conversationTools
            }
            .padding(Space.s4)
        }
        .bottomScrollFade()
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if let deleted = model.deletedThread {
                UndoBar("Deleted “\(deleted.title)”", until: deleted.until) { Task { await model.undoThreadDelete() } }
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
        }
    }

    static var entryPlaceholder: some View {
        placeholder("Ask anything")
            .font(Typeface.tileRow)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var entryField: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: "sparkles")
                .font(Typeface.tileRow)
                .dynamicTypeSize(...DynamicTypeSize.large)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if prompt.isEmpty { Self.entryPlaceholder }
                TextField("Ask anything", text: $prompt, prompt: Text(""), axis: .vertical)
                    .focused($isTyping)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
                    .submitLabel(.send)
                    .onSubmit { sendPrompt() }
                    // A field that wraps gets a new line from Return instead of a submit.
                    .onChange(of: prompt) { _, words in
                        guard words.contains("\n") else { return }
                        prompt = words.replacingOccurrences(of: "\n", with: "")
                        sendPrompt()
                    }
            }
            composerButtons
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    @ViewBuilder private var suggestionPills: some View {
        // Taken away the moment access is, not when the next ones are read.
        let shown = suggested.filter { suggestion in
            #if DEBUG
            if Self.sampleSuggestions != nil { return true }
            #endif
            return model.grantedReadModules.contains(suggestion.module)
        }
        if !shown.isEmpty {
            AskFlow {
                ForEach(shown) { suggestion in
                    HeaderPill(suggestion.title, primaryText: true) {
                        if hasSampleSuggestions {
                            prompt = suggestion.question
                            isTyping = true
                        } else {
                            send(suggestion.question)
                        }
                    }
                }
            }
        }
    }

    /// Each conversation opens at its own newest message.
    private func openThread(_ conversation: UUID?) {
        startedAtBottom = false
        atBottom = true
        attached = []
        open = .thread(conversation)
    }

    private func newThread() {
        dictation.stop()
        openThread(UUID())
        isTyping = true
    }

    private func leaveThread() {
        dictation.stop()
        isTyping = false
        attached = []
        open = .entry
    }

    private var dictationProblemSheet: some View {
        // Keep the measured scroll view at the sheet root. sheetHeader supplies the fitted detent.
        ScrollView {
            EmptyCard(dictation.problem ?? "", systemImage: "mic") {
                if dictation.needsSettings {
                    SystemSettingsPill("Turn it on", isProminent: true)
                } else {
                    HeaderPill("Try again", isProminent: true) {
                        dictation.clearProblem()
                        startDictation()
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .sheetHeader("Can’t hear you") { dictation.clearProblem() }
        .presentationBackground { Backdrop() }
    }

    private var conversationTools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) { toolButtons(expands: false) }
            VStack(spacing: Space.s2) { toolButtons(expands: true) }
        }
    }

    @ViewBuilder
    private func toolButtons(expands: Bool) -> some View {
        if model.canRetryRead(in: conversationKey) {
            HeaderPill("Try again", systemImage: "arrow.clockwise", expands: expands) {
                Task { if canUse() { await model.retryRead(in: conversationKey) } }
            }
        }
        if !model.laterItems.isEmpty, let showUpcoming = model.onShowUpcoming {
            HeaderPill("Upcoming", systemImage: "bell", expands: expands) {
                model.highlightedFollowUp = nil
                showUpcoming()
            }
        }
    }

    private var loadingCard: some View {
        PageShape(.list)
    }

    private func aboutChip(_ item: AIAskContext) -> some View {
        let theme = Theme.current
        var shown = aboutThing
        if isPermitSample { shown = ("Backcountry permit", true) }
        return AskRow(module: item.module,
                      title: shown?.title ?? model.grants[item.module]?.name ?? item.module.rawValue.capitalized,
                      detail: "What you were on", isPDF: shown?.isPDF == true)
            .task(id: model.grants[item.module]?.read == true) {
                if !isPermitSample { aboutThing = await model.thing(item) }
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func quickPromptsRow(for item: AIAskContext) -> some View {
        AskFlow {
            ForEach(Self.quickPrompts(for: item.module), id: \.self) { text in
                HeaderPill(text, primaryText: true) { askAbout(item, title: text) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func askAbout(_ item: AIAskContext, title: String) {
        Task {
            guard canUse(), !isPermitSample else { return }
            await model.ask(Self.question(for: title), about: item, conversationID: conversationKey)
        }
    }

    static func question(for title: String) -> String {
        switch title {
        case "Sum it up": "Summarize this"
        case "Make tasks": "Add task from this"
        default: title
        }
    }

    static func quickPrompts(for module: ModuleID) -> [String] {
        switch module {
        case .mail: ["Summarize this email", "Draft a reply", "Add task from this"]
        case .messages: ["Summarize this message", "Add task from this"]
        case .reader: ["Sum it up", "What do we need to bring?", "Make tasks"]
        case .web: ["Summarize this", "Save a note", "Add task from this"]
        case .calendar: ["Check my schedule", "Move this to tomorrow", "Add task for this"]
        case .tasks: ["Mark this done", "Move this to tomorrow", "What else is due?"]
        case .social: ["Summarize this post", "Add task from this"]
        default: ["Summarize this", "Add task from this"]
        }
    }

    private var emptyGrantState: some View {
        EmptyCard(
            model.hasAnyGrant ? "What Ask can read" : "Ask Totality can’t see anything yet", systemImage: "sparkles",
            detail: "Choose which modules it may read, and which ones it may suggest changes in. It always asks you before sending, posting or deleting anything."
        ) {
            VStack(spacing: Space.s2) {
                ForEach(model.orderedGrants, id: \.module) { grant in
                    accessRow(grant)
                }
                HeaderPill("Choose what it can use", systemImage: "slider.horizontal.3", isProminent: true) {
                    showingAccess = true
                }
            }
        }
        .onAppear { offeringAccess = true }
    }

    private func accessRow(_ grant: AIAccessGrant) -> some View {
        let theme = Theme.current
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s3))
        return layout {
            TileIconSquare(Self.mark(grant.module).icon, color: Self.mark(grant.module).color, size: Space.s7)
            Text(grant.name)
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HeaderPill(grant.read ? "Can read" : "Let it read", isProminent: !grant.read) {
                Task { await model.setAccessMode(grant.module, to: grant.read ? .off : .read) }
            }
            .accessibilityLabel(grant.read ? "Ask can read \(grant.name). Turn off" : "Let Ask read \(grant.name)")
        }
    }

    @ViewBuilder
    private func messageRow(_ message: AIMessage) -> some View {
        let theme = Theme.current
        if message.role == .user {
            VStack(alignment: .trailing, spacing: Space.s1) {
                if let about = message.aboutLabel {
                    Text("About: \(about)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Text(message.text)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.accentOn.color)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                    .background(theme.accent.color, in: UnevenRoundedRectangle(
                        topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.card,
                        bottomTrailingRadius: Metric.tileBleed, topTrailingRadius: Radius.card
                    ))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? Space.s3 : Space.s8)
        } else {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                // The day is its card alone, and a choice sits in the card that asks for it.
                if message.brief == nil && !isPermitSample { replyCard(message) }
                if let brief = message.brief {
                    AskDayCard(brief: brief) { module, hit in
                        guard canUse() else { return }
                        openSource(module, hit)
                    }
                }
                if let search = message.webSearch {
                    searchCard(messageID: message.id, search: search)
                        .allowsHitTesting(!isPermitSample)
                }
                if let plan = message.plan {
                    planCard(messageID: message.id, plan: plan)
                } else if let proposal = message.proposal {
                    proposalCard(messageID: message.id, proposal: proposal)
                }
            }
            .padding(.trailing, initialAbout != nil && message.webSearch != nil ? 0 : (dynamicTypeSize.isAccessibilitySize ? Space.s3 : Space.s6 + Space.s2))
        }
    }

    private func replyCard(_ message: AIMessage) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            if let claims = message.claims, !claims.isEmpty {
                ForEach(Array(claims.enumerated()), id: \.offset) { _, claim in
                    answerText(claim.text)
                    if let source = claim.source {
                        Divider()
                        AskRow(module: source.module, title: source.title,
                               detail: source.page ?? model.grants[source.module]?.name ?? source.module.rawValue.capitalized,
                               isPDF: source.page != nil) {
                            guard canUse() else { return }
                            openSource(source.module, source.hit)
                        }
                    } else {
                        Text("Ask’s own words, not from a source")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                // An answer stopped part way says so after its parts.
                if message.text.hasSuffix(AIModel.stoppedNote) { answerText(AIModel.stoppedNote) }
            } else {
                answerText(message.text)
            }
            if let source = message.sourcesRead.first {
                let label = message.sourcesRead.count == 1 ? source.label : "Sources read (\(message.sourcesRead.count))"
                DisclosureGroup {
                    ForEach(message.sourcesRead) { usage in
                        Text(usage.label)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(usage.items ?? [], id: \.self) { hit in
                            Button {
                                guard canUse(), model.mayOpenSource(hit) else { return }
                                onOpenActivitySource?(hit)
                            } label: {
                                Text(hit.title)
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .accessibilityHint("Opens it")
                        }
                    }
                } label: {
                    GlassChip(label, wraps: true)
                }
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .tint(theme.textSecondary.color)
            }
            if message.plan == nil, message.proposal == nil, let choices = message.choices, !choices.isEmpty {
                choiceList(message, choices)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: UnevenRoundedRectangle(
            topLeadingRadius: Radius.card, bottomLeadingRadius: Metric.tileBleed,
            bottomTrailingRadius: Radius.card, topTrailingRadius: Radius.card
        ))
    }

    private func answerText(_ text: String) -> some View {
        Text(text)
            .font(Typeface.tileRow)
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineSpacing(Space.s1)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    /// Opens the thing itself, checked now. Without one, its part of the app.
    private func openSource(_ module: ModuleID, _ hit: SearchHit?) {
        if let hit {
            if model.mayOpenSource(hit) { onOpenActivitySource?(hit) }
        } else if model.grantedReadModules.contains(module) {
            onOpenModule?(module)
        } else {
            model.notice = "Ask can’t read that anymore, so it wasn’t opened."
        }
    }

    private func proposalCard(messageID: UUID, proposal: AIProposedAction) -> some View {
        let theme = Theme.current
        let isEditing = editingProposalID == messageID
        let moduleName = model.grants[proposal.module]?.name ?? proposal.module.rawValue.capitalized
        let label = Text(proposal.heading)
            .font(Typeface.tileLabel)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        return VStack(alignment: .leading, spacing: Space.s2) {
            if proposal.status == .pending, !proposal.isSending {
                label
            } else {
                let badge = proposal.isSending ? "Sending" : proposal.outcome ?? statusBadge(proposal.status)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        label.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        GlassChip(badge)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: Space.s1) {
                        label
                        GlassChip(badge, wraps: true)
                    }
                }
            }
            if isEditing {
                WritingBox("Edit proposal", text: $editedBody, height: Space.s8 + Space.s6)
                PlainEditorBar(text: $editedBody, mentions: false)
            } else if proposal.kind != .callPerson, proposal.kind != .sendPhotos {
                Text(proposal.body)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if proposal.kind == .replyPost, let quote = proposal.metadata["quote"], !quote.isEmpty {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(proposal.recipientOrTarget ?? "").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    Text(quote).font(Typeface.callout).foregroundStyle(theme.textPrimary.color).lineLimit(4)
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Replying to \(proposal.recipientOrTarget ?? ""): \(quote)")
            }
            if proposal.kind == .sendPhotos, model.grantedReadModules.contains(.photos) {
                photoPicks(messageID: messageID, proposal: proposal)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                if proposal.kind == .replyPost { Text("Not a new post") }
                if let mailbox = proposal.metadata["mailbox"] {
                    Text("From \(mailbox)")
                }
                if proposal.kind == .scheduleReview, let subject = proposal.metadata["subject"] {
                    Text(subject)
                }
                if proposal.kind == .replyEmail || proposal.kind == .newEmail {
                    let subject = proposal.metadata["subject"] ?? proposal.subtitle ?? "Reply"
                    Text("To \(proposal.recipientEmail) · \(subject)")
                } else if proposal.kind == .callPerson {
                    Text([proposal.body, proposal.subtitle].compactMap { $0 }.joined(separator: " · "))
                } else if [.sendMessage, .sendPhotos, .replyPost, .shareDoc].contains(proposal.kind) {
                    if let subtitle = proposal.subtitle { Text(subtitle) }
                } else if let recipient = proposal.recipientOrTarget, recipient != moduleName {
                    Text("To \(recipient)" + (proposal.subtitle.map { " · \($0)" } ?? ""))
                } else if let subtitle = proposal.subtitle {
                    Text(subtitle)
                }
                if let overlap = model.overlapNote(for: proposal) { Text(overlap) }
            }
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            if let reason = proposal.reason {
                Text(reason)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if proposal.status == .pending, let consequence = proposal.consequence {
                Label(consequence, systemImage: proposal.kind == .sendPhotos ? "lock" : "exclamationmark.circle")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = proposal.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = proposal.note {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let module = proposal.opens, module != .social, let onOpenModule {
                HeaderPill(module == .mail ? "Open in Mail" : "Open in Messages", expands: true) {
                    guard canUse() else { return }
                    onOpenModule(module)
                }
            }
            if proposal.status == .pending, !proposal.isSending {
                let actions = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: Space.s2))
                    : AnyLayout(HStackLayout(spacing: Space.s2))
                actions {
                    HeaderPill(proposal.failure == nil ? proposal.kind.approveLabel : "Try again", isProminent: true, expands: true) {
                        let overrideBody = isEditing ? editedBody : nil
                        editingProposalID = nil
                        Task {
                            guard canUse() else { return }
                            await model.approve(messageID: messageID, editedBody: overrideBody)
                            // A post or reply is finished in Social's own composer.
                            let done = model.messages.first { $0.id == messageID }?.proposal
                            if done?.opens == .social, canUse() { onOpenModule?(.social) }
                        }
                    }
                    if proposal.kind.isEditable {
                        HeaderPill(isEditing ? "Cancel" : "Edit", expands: true) {
                            if isEditing {
                                editingProposalID = nil
                            } else {
                                editedBody = proposal.body
                                editingProposalID = messageID
                            }
                        }
                        .accessibilityLabel(isEditing ? "Cancel edit" : "Edit")
                    }
                    HeaderPill("No", expands: true) {
                        editingProposalID = nil
                        Task { await model.decline(messageID: messageID) }
                    }
                    .accessibilityLabel("No, don’t do it")
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }

    /// The photos a send covers. Tapping one leaves it out or puts it back.
    private func photoPicks(messageID: UUID, proposal: AIProposedAction) -> some View {
        let offered = (proposal.metadata["offeredIDs"] ?? proposal.metadata["itemIDs"] ?? "").split(separator: ",").map(String.init)
        let chosen = Set(proposal.itemIDs)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s2), count: 3), spacing: Space.s2) {
            ForEach(Array(offered.enumerated()), id: \.element) { index, id in
                let picked = chosen.contains(id)
                Button {
                    Task { await model.setPicked(id, !picked, messageID: messageID) }
                } label: {
                    AskPhotoPick(id: id, isPicked: picked, load: askThumbnail)
                }
                .buttonStyle(SoftPress())
                .disabled(proposal.status != .pending || (picked && chosen.count == 1))
                .accessibilityLabel("Photo \(index + 1) of \(offered.count)")
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
    }

    /// Reversible steps approved together, then a receipt with a short Undo.
    @ViewBuilder private func planCard(messageID: UUID, plan: AIPlan) -> some View {
        if plan.status == .applied, plan.applied.contains(where: { $0.undone != true }) {
            receiptCard(messageID: messageID, plan: plan)
        } else {
            stepsCard(messageID: messageID, plan: plan)
        }
    }

    /// One row for each thing done, with its own Undo while there's still time.
    private func receiptCard(messageID: UUID, plan: AIPlan) -> some View {
        let theme = Theme.current
        let rows = plan.applied.compactMap { item in
            plan.steps.first { $0.id == item.stepID }.map { (step: $0, item: item) }
        }
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = plan.undoUntil.map { Int($0.timeIntervalSince(context.date).rounded(.up)) } ?? 0
            VStack(alignment: .leading, spacing: Space.s3) {
                ForEach(rows, id: \.step.id) { row in
                    if row.step.id != rows.first?.step.id { Divider() }
                    receiptRow(messageID: messageID, step: row.step, item: row.item,
                               canUndo: left > 0 && plan.undoUntil != nil && plan.canUndo(row.item))
                }
                if plan.failed?.isEmpty == false, let receipt = plan.receipt {
                    Text(receipt)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if left > 0, plan.applied.filter({ plan.canUndo($0) }).count > 1 {
                    HeaderPill("Undo all · \(left) s", expands: true) {
                        Task { await model.undoPlan(messageID: messageID) }
                    }
                }
                if plan.failed?.isEmpty == false { tryAgain(messageID) }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
        }
    }

    private func receiptRow(messageID: UUID, step: AIProposedAction, item: AIPlan.Applied, canUndo: Bool) -> some View {
        let theme = Theme.current
        let words = step.receipt(result: item.result)
        let done = item.undone == true
        // A saved note opens from its row.
        let note: SearchHit? = step.kind == .saveReaderNote && !done
            ? item.undo?["created"].map { SearchHit(module: .reader, itemID: $0, title: step.metadata["title"] ?? "Note") } : nil
        let lines = VStack(alignment: .leading, spacing: Space.s1) {
            Text(words.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
            if let detail = done ? "Undone" : words.detail {
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s3))
        return layout {
            TileIconSquare(Self.mark(step.module).icon, color: Self.mark(step.module).color, size: Space.s7)
            if let note, let onOpenActivitySource {
                Button {
                    guard canUse(), model.canOpen(note) else { return }
                    onOpenActivitySource(note)
                } label: { lines }
                .buttonStyle(SoftPress())
                .accessibilityHint("Opens the note in Reader")
            } else {
                lines.accessibilityElement(children: .combine)
            }
            if canUndo {
                HeaderPill("Undo") { Task { await model.undoStep(messageID: messageID, stepID: step.id) } }
                    .accessibilityLabel("Undo, \(words.title)")
            }
            if !done {
                Image(systemName: "checkmark")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.success.color)
                    .accessibilityLabel("Done")
            }
        }
    }

    /// Each part of the app's own picture and color, the ones Home uses.
    static func mark(_ module: ModuleID) -> (icon: String, color: Color) {
        (ModuleMark.icon(module), ModuleMark.color(module))
    }

    private func tryAgain(_ messageID: UUID) -> some View {
        HeaderPill("Try again", systemImage: "arrow.clockwise", expands: true) {
            Task {
                guard canUse() else { return }
                await model.approvePlan(messageID: messageID)
            }
        }
    }

    private func stepsCard(messageID: UUID, plan: AIPlan) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text("Guided plan")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                GlassChip(plan.status == .applied && plan.failed?.isEmpty == false ? "Partly done" : planBadge(plan.status))
            }
            ForEach(plan.steps) { step in
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("\(model.grants[step.module]?.name ?? step.module.rawValue.capitalized) · \(step.body)")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    ForEach([step.subtitle, plan.status == .pending ? model.overlapNote(for: step) : nil,
                             plan.status == .pending ? step.consequence : nil].compactMap { $0 }, id: \.self) { detail in
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.steps + plan.followUps) { action in
                if let reason = action.reason {
                    Text("\(action.title) · \(reason)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(plan.followUps) { action in
                Text("Review separately · \(action.title) \(action.recipientOrTarget ?? "")")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
            }
            if let receipt = plan.receipt {
                Text(receipt)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            switch plan.status {
            case .pending:
                let actions = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s2))
                actions {
                    HeaderPill(plan.steps.count == 1 ? "Do it" : "Do all \(plan.steps.count)", isProminent: true, expands: true) {
                        Task {
                            guard canUse() else { return }
                            await model.approvePlan(messageID: messageID)
                        }
                    }
                    HeaderPill("No", expands: true) { Task { await model.declinePlan(messageID: messageID) } }
                }
            default:
                EmptyView()
            }
            if plan.failed?.isEmpty == false, plan.status == .applied || plan.status == .failed { tryAgain(messageID) }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }

    private func planBadge(_ status: AIPlan.Status) -> String {
        switch status {
        case .pending: "Needs approval"
        case .applied: "Applied"
        case .undone: "Undone"
        case .declined: "Declined"
        case .failed: "Not applied"
        }
    }

    private var isPermitSample: Bool {
        #if DEBUG
        Self.samplePage == "ask-here"
        #else
        false
        #endif
    }

    private var searchPrivacy: some View {
        Text("Only these words leave your iPhone, to Totality Web Search (SearXNG).")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The exact words, editable, before they leave the iPhone. Nothing is asked of the web until Search.
    private func searchCard(messageID: UUID, search: AIWebSearch) -> some View {
        let theme = Theme.current
        let words = Binding(get: { searchEdits[messageID] ?? search.query }, set: { searchEdits[messageID] = $0 })
        let trimmed = words.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let offered = search.status == .pending || search.status == .failed && search.problem?.canRetry == true
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(search.status == .searched ? "Searched the web for" : "Search the web for")
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary.color)
            if search.status == .failed, let problem = search.problem {
                Label(problem.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offered {
                if initialAbout != nil && search.status == .pending {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "globe").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                        TextField("Words sent to web search", text: words, axis: .vertical)
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                    }
                    .raisedField()
                    if !isPermitSample {
                        searchPrivacy
                    }
                } else {
                    WritingBox("Words sent to web search", text: words, height: Space.s8)
                    searchPrivacy
                }
                HStack(spacing: Space.s2) {
                    HeaderPill(search.status == .failed ? "Try again" : "Search", isProminent: true, expands: true) {
                        let query = words.wrappedValue
                        Task {
                            guard canUse(), !isPermitSample else { return }
                            await model.runWebSearch(messageID: messageID, query: query)
                        }
                    }
                    .disabled(trimmed.isEmpty || words.wrappedValue.count > 300)
                    if search.status == .pending {
                        HeaderPill("No", expands: true, primaryText: initialAbout != nil) {
                            guard !isPermitSample else { return }
                            Task { await model.cancelWebSearch(messageID: messageID) }
                        }
                        .accessibilityLabel("No, don’t search")
                    }
                }
            } else {
                Text("“\(search.query)”")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if search.status == .cancelled {
                    HeaderPill("Search the web", systemImage: "magnifyingglass", expands: true) {
                        Task { await model.offerWebSearch(messageID: messageID) }
                    }
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }

    /// Ask found more than one item that fits. Picking one turns it into a normal proposal to approve.
    /// Short answers are two buttons side by side; anything with more to tell apart is a list.
    static func isShortChoice(_ choices: [AIProposedAction]) -> Bool {
        choices.count == 2 && choices.allSatisfy {
            ![.sendMessage, .replyPost, .callPerson].contains($0.kind) && $0.module != .mail
                && $0.subtitle == nil && $0.body.count <= 24
        }
    }

    @ViewBuilder private func choiceList(_ message: AIMessage, _ choices: [AIProposedAction]) -> some View {
        let theme = Theme.current
        if let prompt = message.choicePrompt, !message.text.hasPrefix(prompt) {
            answerText(prompt)
        }
        if Self.isShortChoice(choices) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { choiceButtons(message.id, choices) }
                VStack(spacing: Space.s2) { choiceButtons(message.id, choices) }
            }
        } else {
                ForEach(choices) { choice in
                    Button {
                        Task { await model.choose(messageID: message.id, choiceID: choice.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            // The posts tell the choices apart. The reply is the same for each.
                            Text(choice.kind == .sendMessage ? (choice.recipientOrTarget ?? choice.body)
                                : choice.kind == .replyPost ? (choice.metadata["quote"] ?? choice.body)
                                : choice.kind == .callPerson ? (choice.recipientOrTarget ?? choice.body) : choice.body)
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(choice.kind == .replyPost ? 2 : nil)
                            if choice.module == .mail, let recipient = choice.recipientOrTarget {
                                Text([choice.metadata["mailbox"], recipient, choice.metadata["subject"]].compactMap { $0 }.joined(separator: " · "))
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            if let subtitle = choice.kind == .sendMessage ? choice.body
                                : choice.kind == .callPerson ? [choice.body, choice.subtitle].compactMap({ $0 }).joined(separator: " · ") : choice.subtitle {
                                Text(subtitle)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityHint("Drafts this for your approval")
                }
        }
    }

    private func choiceButtons(_ messageID: UUID, _ choices: [AIProposedAction]) -> some View {
        ForEach(choices) { choice in
            HeaderPill(choice.body, expands: true) {
                Task { await model.choose(messageID: messageID, choiceID: choice.id) }
            }
            .accessibilityHint("Drafts this for your approval")
        }
    }

    private func statusBadge(_ status: AIProposedAction.Status) -> String {
        switch status {
        case .pending: "Needs approval"
        case .approved: "Approved"
        case .declined: "Declined"
        }
    }

    private var thinkingCard: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            ProgressView()
                .tint(theme.accent.color)
                .accessibilityHidden(true)
            Text("Thinking on this device…")
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: 0)
        }
        .itemCard()
    }

    @ViewBuilder private var permissionRequest: some View {
        #if DEBUG
        if Self.samplePage == "m-grant" {
            sampleAccessMenu
        } else if let missing = model.missingGrant(in: conversationKey) {
            missingPermissionCard(for: missing)
        }
        #else
        if let missing = model.missingGrant(in: conversationKey) {
            missingPermissionCard(for: missing)
        }
        #endif
    }

    enum GrantChoice: Hashable {
        case mode(AIAccessMode)
        case once

        var title: String {
            if case .mode(let mode) = self { return mode.title }
            return "Just this once"
        }

        var icon: String {
            if case .mode(let mode) = self { return mode.systemImage }
            return "clock"
        }
    }

    static func grantChoices(modes: [AIAccessMode], canAllowOnce: Bool) -> [GrantChoice] {
        modes.map(GrantChoice.mode) + (canAllowOnce ? [.once] : [])
    }

    #if DEBUG
    // A native Menu cannot start open. Draw its choices without a live grant or retry target.
    private var sampleAccessMenu: some View {
        let choices = Self.grantChoices(modes: AIAccessMode.allCases, canAllowOnce: true)
        return VStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
                if choice != choices.first { RowLine() }
                HStack {
                    Text(choice.title).font(Typeface.callout)
                    Spacer()
                    Image(systemName: choice.icon).accessibilityHidden(true)
                }
                .padding(.horizontal, Space.s4)
                .frame(minHeight: Metric.headerButton)
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .frame(maxWidth: Metric.formWidth * 0.6)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card))
        .frame(maxWidth: .infinity)
    }
    #endif

    private func accessMenu(for module: ModuleID, name: String) -> some View {
        let grant = model.grants[module]
        let choices = Self.grantChoices(modes: grant.map(AIAccessView.choices) ?? [.off, .read],
                                        canAllowOnce: model.canAllowOnce(for: module, in: conversationKey))
        return PillMenu("\(name) access: \((grant?.mode ?? .off).title)") {
            ForEach(choices, id: \.self) { choice in
                Button(choice.title, systemImage: choice.icon) {
                    switch choice {
                    case .once: retry(for: module, once: true)
                    case .mode(.read): retry(for: module, once: false)
                    case .mode(let mode): Task { await model.setAccessMode(module, to: mode) }
                    }
                }
            }
        }
        .disabled(grantingRead || model.phase == .thinking)
    }

    private func missingPermissionCard(for module: ModuleID) -> some View {
        let theme = Theme.current
        let name = model.grants[module]?.name ?? module.rawValue.capitalized
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("\(name) is turned off")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("To help with this, it needs Read access on \(name).")
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if model.canAllowOnce(for: module, in: conversationKey) {
                HeaderPill("Allow this once", isProminent: true) { retry(for: module, once: true) }
                    .disabled(grantingRead || model.phase == .thinking)
            }
            HeaderPill("Turn on for \(name)", isProminent: true) { retry(for: module, once: false) }
                .disabled(grantingRead || model.phase == .thinking)
            accessMenu(for: module, name: name)
        }
        .itemCard()
    }

    private func retry(for module: ModuleID, once: Bool) {
        grantingRead = true
        Task {
            defer { grantingRead = false }
            await model.retryWithAccess(to: module, once: once, conversationID: conversationKey, canUse: canUse)
        }
    }

    private var activitySheet: AIActivityView {
        AIActivityView(model: model, onOpenSource: activitySourceHandler, onDone: { showingActivity = false })
    }

    private var activitySourceHandler: ((SearchHit) -> Void)? {
        guard onOpenActivitySource != nil else { return nil }
        return { source in
            pendingActivitySource = source
            showingActivity = false
        }
    }

    private func openPendingActivitySource() {
        guard let source = pendingActivitySource else { return }
        pendingActivitySource = nil
        guard canUse() else { return }
        if model.canOpen(source) { onOpenActivitySource?(source) }
    }

    @ViewBuilder
    private var modelNoticeCard: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            switch model.localModelStatus {
            case .downloading(let progress):
                Text("Downloading on-device model…")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                ProgressView(value: progress)
                    .tint(theme.accent.color)
                HStack {
                    Text("\(model.preferredModel.name) · \(Int((progress * 100).rounded()))% of \(model.preferredModel.sizeLabel)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    HeaderPill("Pause") { model.cancelModelDownload() }
                }
                Text("You can leave this screen. On iPhone the download can continue in the background.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            case .failed(let message):
                Text("Couldn't download local model")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.danger.color)
                Text(message)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        HeaderPill("Try again", isProminent: true) {
                            Task { await model.downloadLocalModel() }
                        }
                        HeaderPill("Model details") { showingModel = true }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HeaderPill("Try again", isProminent: true, expands: true) {
                            Task { await model.downloadLocalModel() }
                        }
                        HeaderPill("Model details", expands: true) { showingModel = true }
                    }
                }
            default:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        quickSummaryWords.lineLimit(1)
                        Spacer(minLength: 0)
                        quickSummaryButtons
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        quickSummaryWords
                        quickSummaryButtons
                    }
                }
            }
        }
        .itemCard()
    }

    private var quickSummaryWords: some View {
        Text("Running in quick-summary mode")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private var quickSummaryButtons: some View {
        HStack(spacing: Space.s2) {
            HeaderPill("Download model (\(model.preferredModel.sizeLabel))", systemImage: "arrow.down.circle", iconOnly: true) {
                Task { await model.downloadLocalModel() }
            }
            HeaderPill("Model details", systemImage: "info.circle", iconOnly: true) { showingModel = true }
        }
    }

    /// A quick summary lists three things and says how many more there are.
    static func wasCutShort(_ message: AIMessage?) -> Bool {
        guard let message, message.role == .assistant else { return false }
        return message.text.contains(/\n…and [0-9]+ more$/.anchorsMatchLineEndings())
    }

    private var composerBar: some View {
        let theme = Theme.current
        return VStack(spacing: Space.s2) {
            if !attached.isEmpty {
                AskChips(attached: $attached)
            }
            HStack(spacing: Space.s2) {
                HeaderPill("Attach", systemImage: "plus", iconOnly: true) {
                    isTyping = false
                    attaching = true
                }
                TextField("Ask Totality", text: $prompt, prompt: placeholder("Ask"))
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textPrimary.color)
                    .raisedField()
                    .focused($isTyping)
                    .onSubmit { sendPrompt() }
                composerButtons
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .background(Backdrop())
    }

    /// The mic, Send once there are words, and Stop while listening or answering.
    @ViewBuilder private var composerButtons: some View {
        let hasWords = !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if dictation.isListening {
            HeaderPill("Stop listening", systemImage: "stop.fill", isProminent: true, iconOnly: true) { dictation.stop() }
        } else if dictation.isAvailable {
            HeaderPill("Start on-device dictation", systemImage: "mic", iconOnly: true) { startDictation() }
        }
        if model.phase == .thinking {
            HeaderPill("Stop answer", systemImage: "stop.fill", isProminent: true, iconOnly: true) { model.stopThinking() }
        } else if hasWords || !dictation.isAvailable {
            HeaderPill("Send", systemImage: "arrow.up", isProminent: true, iconOnly: true, action: sendPrompt)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.5)
        }
    }

    /// Something Ask can't read is taken out first, so the question isn't answered from something else.
    private var canSend: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attached.allSatisfy { $0.problem == nil }
    }

    private func startDictation() {
        let before = prompt
        Task {
            await dictation.start { text in
                prompt = before.isEmpty ? text : before + " " + text
            }
        }
    }

    private func sendPrompt() {
        let text = prompt
        // Return while an answer is being written leaves the words in the field.
        guard canSend, model.phase != .thinking else { return }
        if dictation.isListening { dictation.stop() }
        justSent = true
        prompt = ""
        send(text)
    }

    private func send(_ text: String) {
        // The answer and its buttons need the room the keyboard takes.
        isTyping = false
        if showsEntry { openThread(UUID()) }
        let conversation = conversationKey
        let handed = attached
        attached = []
        Task {
            guard canUse() else { return }
            guard handed.isEmpty else {
                await model.ask(text, attached: handed, about: initialAbout, conversationID: conversation)
                return
            }
            await model.ask(text, about: initialAbout, conversationID: conversation)
        }
    }

    #if DEBUG
    /// Opens the sheet or thread a picture asks for, over made-up data.
    private func applyDebugRoute() {
        switch Self.samplePage {
        case "ask-on", "ask-day", "ask-here", "ask-do", "ask-all", "m-grant": open = .thread(nil)
        case "dictate": dictation.showDeniedMicrophone()
        case "askaccess": showingAccess = true
        default: break
        }
    }
    #endif
}

private struct AskSheetHeight: ViewModifier {
    let scoped: Bool
    let compact: PresentationDetent
    @Binding var selection: PresentationDetent

    func body(content: Content) -> some View {
        if scoped {
            content.underGrabber()
                .presentationDetents([compact, .large], selection: $selection)
                .presentationDragIndicator(.visible)
        } else {
            content.presentationDetents([.large])
        }
    }
}

private struct ReviewKey: Equatable {
    let message: UUID?
    let ready: Bool
}

private struct SuggestionKey: Equatable {
    let modules: Set<ModuleID>
    let ready: Bool
}

/// Where Ask Totality's conversation scrolls to on open and while messages arrive.
enum AIScroll {
    static let bottom = "ai-bottom"

    // The permit preview starts with context and prompts above a pending search.
    static func startsAtTop(empty: Bool, permitPreview: Bool) -> Bool {
        empty || permitPreview
    }

    /// Follows new messages when already pinned at the bottom or right after sending one yourself.
    static func follows(atBottom: Bool, newestIsOwn: Bool) -> Bool {
        atBottom || newestIsOwn
    }
}
