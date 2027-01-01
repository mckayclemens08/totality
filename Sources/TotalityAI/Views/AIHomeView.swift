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

    @State private var detent: PresentationDetent = .medium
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
    @State private var reviewingSearch: UUID?
    @State private var searchQuery = ""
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
        _detent = State(initialValue: about == nil ? .large : .medium)
        self.initialAbout = about
        self.onClose = onClose
        self.onOpenActivitySource = onOpenActivitySource
        self.onOpenModule = onOpenModule
        self.autoSummarize = autoSummarize
        self.canUse = canUse
    }

    private var scopedConversation: UUID? { initialAbout != nil || autoSummarize ? conversation : nil }

    private var visibleMessages: [AIMessage] {
        #if DEBUG
        if let sample = Self.sampleThread { return sample }
        #endif
        guard let scopedConversation else { return model.messages }
        return model.messages.filter { $0.conversationID == scopedConversation }
    }

    /// The answer being written in this conversation.
    private var writing: AIMessage? {
        guard let partial = model.partial,
              scopedConversation == nil || partial.conversationID == scopedConversation else { return nil }
        return partial
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if model.phase != .idle, model.phase != .loading {
                    privacyBanner
                }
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
                                        if visibleMessages.isEmpty {
                                            quickPromptsRow(for: about)
                                        }
                                    } else if visibleMessages.isEmpty {
                                        if model.hasAnyGrant, !offeringAccess {
                                            readyEmptyState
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
                                    if let missing = model.missingGrant(in: scopedConversation) {
                                        missingPermissionCard(for: missing)
                                    }
                                    // The end of the chat. The notice and tools sit under it, so following a
                                    // new answer never leaves the answer behind them.
                                    Color.clear
                                        .frame(height: Space.hairline)
                                        .id(AIScroll.bottom)
                                        .onAppear { atBottom = true }
                                        .onDisappear { atBottom = false }
                                    if !model.localModelStatus.isReady {
                                        modelNoticeCard
                                    }
                                }
                                conversationTools
                            }
                            .padding(Space.s4)
                            .frame(minHeight: geo.size.height, alignment: .top)
                        }
                        // A chat starts at its newest message; with no messages yet the page starts at the top,
                        // so the status pill doesn't sit over the welcome card (sim walkthrough 2026-12-14).
                        .defaultScrollAnchor(visibleMessages.isEmpty ? .top : .bottom)
                        .bottomScrollFade()
                        .topScrollFade()
                        .onChange(of: model.missingGrant(in: scopedConversation)) { _, missing in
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
                            guard scopedConversation == nil, let id = model.requestedReview else { return }
                            startedAtBottom = true
                            atBottom = false
                            await Task.yield()
                            guard model.requestedReview == id else { return }
                            proxy.scrollTo(id, anchor: .top)
                            model.requestedReminder = nil
                        }
                        .onAppear {
                            guard model.requestedReview == nil, !startedAtBottom, !visibleMessages.isEmpty else { return }
                            startedAtBottom = true
                            proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            Task {
                                try? await Task.sleep(for: .milliseconds(150))
                                guard atBottom else { return }
                                proxy.scrollTo(AIScroll.bottom, anchor: .bottom)
                            }
                        }
                        .onChange(of: visibleMessages.last?.id) {
                            guard let last = visibleMessages.last else { return }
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
                            if !startedAtBottom, model.phase == .ready, !visibleMessages.isEmpty {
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
            .clearsBottomBar()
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
            .sheet(isPresented: Binding(get: { reviewingSearch != nil }, set: { if !$0 { reviewingSearch = nil } })) {
                if let id = reviewingSearch { searchSheet(messageID: id) }
            }
            .onDisappear {
                dictation.stop()
                model.dropDraft()
            }
            // About one item nothing is started early: reading it may use up one-time access.
            .onChange(of: prompt) { _, words in
                defer { justSent = false }
                if justSent, words.isEmpty { return }
                if initialAbout == nil, scenePhase == .active { model.draftChanged(words) }
            }
            .onChange(of: scenePhase) { _, scene in
                if scene != .active { model.dropDraft() }
            }
            .onChange(of: model.requestedReminder, initial: true) {
                // A reply alert lands where everything planned is listed: Tasks' Upcoming.
                if scopedConversation == nil, let id = model.requestedFollowUp, let showUpcoming = model.onShowUpcoming {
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
        .halfSheet(initialAbout != nil, selection: $detent)
        .edgeSwipeBack(onClose)
        .task {
            guard canUse() else { return }
            await model.load()
            guard canUse(), !Task.isCancelled else { return }
            Task { await model.prepare() }
            guard autoSummarize, !didSummarize else { return }
            didSummarize = true
            await model.summarize(initialAbout, conversationID: scopedConversation)
        }
    }

    private var header: some View {
        ModuleHeader("Ask Totality", backTitle: isSheet ? "Close" : "Home", onBack: onClose) {
            HeaderButton("Access settings", systemImage: "lock") { showingAccess = true }
        }
        .padding(.horizontal, Space.s4)
        .headerTop()
        .padding(.bottom, Space.s2)
    }

    private var privacyBanner: some View {
        let names = model.orderedGrants.filter(\.read).map(\.name)
        let access = names.isEmpty ? "No read access" : names.count > 3 ? "Can read \(names.count) areas" : "Can read: \(names.joined(separator: ", "))"
        return GlassChip("\(access) · runs on this device", wraps: true)
            .accessibilityLabel(names.isEmpty ? "No read access, runs on this device" : "Can read \(names.joined(separator: ", ")), runs on this device")
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.s4)
    }

    private var conversationTools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) { toolButtons(expands: false) }
            VStack(spacing: Space.s2) { toolButtons(expands: true) }
        }
    }

    @ViewBuilder
    private func toolButtons(expands: Bool) -> some View {
        if initialAbout != nil, detent == .medium {
            HeaderPill("Expand", systemImage: "arrow.up.left.and.arrow.down.right", expands: expands) { detent = .large }
        }
        if model.canRetryRead(in: scopedConversation) {
            HeaderPill("Try again", systemImage: "arrow.clockwise", expands: expands) {
                Task { if canUse() { await model.retryRead(in: scopedConversation) } }
            }
        }
        if !model.laterItems.isEmpty, let showUpcoming = model.onShowUpcoming {
            HeaderPill("Upcoming", systemImage: "bell", expands: expands) {
                model.highlightedFollowUp = nil
                showUpcoming()
            }
        }
        HeaderPill("Activity log", systemImage: "clock.arrow.circlepath", expands: expands) { showingActivity = true }
        HeaderPill("Model and privacy", systemImage: "cpu", expands: expands) { showingModel = true }
    }

    private var loadingCard: some View {
        LoadingCard("Ask Totality", status: "Loading your conversation")
    }

    private func aboutChip(_ item: AIAskContext) -> some View {
        let theme = Theme.current
        return Label {
            Text(model.grants[item.module]?.name ?? item.module.rawValue.capitalized)
                .font(Typeface.callout.weight(.semibold))
                .multilineTextAlignment(.leading)
        } icon: {
            Image(systemName: "doc.text")
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityHidden(true)
        }
        .foregroundStyle(theme.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    private func quickPromptsRow(for item: AIAskContext) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(Self.quickPrompts(for: item.module), id: \.self) { text in
                    HeaderPill(text, systemImage: "sparkles") {
                        Task {
                            guard canUse() else { return }
                            await model.ask(text, about: item, conversationID: scopedConversation)
                        }
                    }
                }
            }
            .padding(.vertical, Space.s1)
        }
        .scrollClipDisabled()
    }

    private static func quickPrompts(for module: ModuleID) -> [String] {
        switch module {
        case .mail: ["Summarize this email", "Draft a reply", "Add task from this"]
        case .messages: ["Summarize this message", "Add task from this"]
        case .reader, .web: ["Summarize this", "Save a note", "Add task from this"]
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

    private var readyEmptyState: some View {
        EmptyCard(
            "No messages yet", systemImage: "bubble.left"
        )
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
                replyCard(message)
                if let brief = message.brief {
                    briefCard(brief)
                }
                if let search = message.webSearch {
                    searchCard(messageID: message.id, search: search)
                }
                if let plan = message.plan {
                    planCard(messageID: message.id, plan: plan)
                } else if let proposal = message.proposal {
                    proposalCard(messageID: message.id, proposal: proposal)
                } else if let choices = message.choices, !choices.isEmpty {
                    choiceCard(messageID: message.id, prompt: message.choicePrompt, choices: choices)
                }
            }
            .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? Space.s3 : Space.s6 + Space.s2)
        }
    }

    private func replyCard(_ message: AIMessage) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(message.text)
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textPrimary.color)
                .lineSpacing(Space.s1)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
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
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: UnevenRoundedRectangle(
            topLeadingRadius: Radius.card, bottomLeadingRadius: Metric.tileBleed,
            bottomTrailingRadius: Radius.card, topTrailingRadius: Radius.card
        ))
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

    /// Each part of the app's own picture and color, as on its tile.
    static func mark(_ module: ModuleID) -> (icon: String, color: Color) {
        let theme = Theme.current
        let color = switch module {
        case .reader, .mail, .messages, .clock, .calendar: theme.blue.color
        case .player, .social, .contacts: theme.plum.color
        case .health: theme.clay.color
        case .web, .hiking, .groups: theme.pine.color
        default: theme.gold.color
        }
        let icon = switch module {
        case .reader: "doc.text"
        case .mail: "envelope"
        case .messages: "bubble.left"
        case .clock: "clock"
        case .calendar: "calendar"
        case .player: "music.note"
        case .social: "person.2"
        case .contacts: "person.crop.circle"
        case .health: "chart.bar"
        case .web: "globe"
        case .hiking: "figure.hiking"
        case .groups: "person.3"
        case .photos: "photo.on.rectangle"
        default: "checklist"
        }
        return (icon, color)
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

    /// A web search waiting for the person to review the exact query.
    private func searchCard(messageID: UUID, search: AIWebSearch) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Text("Web search")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                GlassChip(searchBadge(search.status))
            }
            Text("“\(search.query)”")
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
            if search.status == .failed, let problem = search.problem {
                Label(problem.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Trying again shows the words again first.
            if search.status == .pending || search.problem?.canRetry == true && search.status == .failed {
                HeaderPill(search.status == .failed ? "Try again" : "Review web search", systemImage: "magnifyingglass",
                           isProminent: true, expands: true) {
                    searchQuery = search.query
                    reviewingSearch = messageID
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }

    private func searchBadge(_ status: AIWebSearch.Status) -> String {
        switch status {
        case .pending: "Needs approval"
        case .searched: "Searched"
        case .cancelled: "Cancelled"
        case .failed: "Didn't run"
        }
    }

    /// The disclosure sheet: the exact query, the provider, and what leaves the iPhone.
    private func searchSheet(messageID: UUID) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Review web search")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Search provider")
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textSecondary.color)
                Text("Totality Web Search · SearXNG")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
            }
            Text("Query sent to the provider")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            WritingBox("Query sent to the provider", text: $searchQuery)
            Text("This text leaves your iPhone when you approve. Private module content is included only if you add it to the query.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s2) {
                HeaderPill("Approve search", isProminent: true, expands: true) {
                    let query = searchQuery
                    reviewingSearch = nil
                    Task {
                        guard canUse() else { return }
                        await model.runWebSearch(messageID: messageID, query: query)
                    }
                }
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchQuery.count > 300)
                HeaderPill("Cancel", expands: true) {
                    reviewingSearch = nil
                    Task { await model.cancelWebSearch(messageID: messageID) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .presentationDetents([.medium])
        .presentationBackground { Backdrop() }
    }

    /// The day at a glance. Every row names the module it came from.
    private func briefCard(_ brief: AIBrief) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text(brief.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textSecondary.color)
            Text("Your daily brief")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            ForEach(Array(brief.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                    Text(row.time)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(minWidth: Space.s8 * 2, alignment: .leading)
                    Text("\(row.text) · \(model.grants[row.module]?.name ?? row.module.rawValue.capitalized)")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let note = brief.note {
                Text(note)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }

    /// Ask found more than one item that fits. Picking one turns it into a normal proposal to approve.
    private func choiceCard(messageID: UUID, prompt: String?, choices: [AIProposedAction]) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            if let prompt {
                Text(prompt)
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textSecondary.color)
            }
            ForEach(choices) { choice in
                Button {
                    Task { await model.choose(messageID: messageID, choiceID: choice.id) }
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
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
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
            HeaderPill("Stop") { model.stopThinking() }
        }
        .itemCard()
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
            if model.canAllowOnce(for: module, in: scopedConversation) {
                HeaderPill("Allow this once", isProminent: true) { retry(for: module, once: true) }
                    .disabled(grantingRead || model.phase == .thinking)
            }
            HeaderPill("Turn on for \(name)", isProminent: true) { retry(for: module, once: false) }
                .disabled(grantingRead || model.phase == .thinking)
        }
        .itemCard()
    }

    private func retry(for module: ModuleID, once: Bool) {
        grantingRead = true
        Task {
            defer { grantingRead = false }
            await model.retryWithAccess(to: module, once: once, conversationID: scopedConversation, canUse: canUse)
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
                Text("Running in quick-summary mode")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text("Download the on-device model for full conversational answers, offline.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        HeaderPill("Download model (\(model.preferredModel.sizeLabel))", isProminent: true) {
                            Task { await model.downloadLocalModel() }
                        }
                        HeaderPill("Model details") { showingModel = true }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        HeaderPill("Download model (\(model.preferredModel.sizeLabel))", isProminent: true, expands: true) {
                            Task { await model.downloadLocalModel() }
                        }
                        HeaderPill("Model details", expands: true) { showingModel = true }
                    }
                }
            }
        }
        .itemCard()
    }

    private var composerBar: some View {
        let theme = Theme.current
        let canSend = !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.phase != .thinking
        return HStack(spacing: Space.s2) {
            TextField("Ask Totality", text: $prompt, prompt: placeholder("Ask anything"))
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textPrimary.color)
                .raisedField()
                .focused($isTyping)
                .onSubmit { sendPrompt() }
            if dictation.isAvailable {
                HeaderPill(dictation.isListening ? "Stop dictation" : "Start on-device dictation",
                           systemImage: dictation.isListening ? "stop.fill" : "mic", isProminent: dictation.isListening,
                           iconOnly: true) {
                    if dictation.isListening {
                        dictation.stop()
                    } else {
                        let before = prompt
                        Task {
                            await dictation.start { text in
                                prompt = before.isEmpty ? text : before + " " + text
                            }
                        }
                    }
                }
            }
            HeaderPill("Send", systemImage: "arrow.up", isProminent: true, iconOnly: true, action: sendPrompt)
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.5)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .background(Backdrop())
    }

    private func sendPrompt() {
        let text = prompt
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if dictation.isListening { dictation.stop() }
        justSent = true
        prompt = ""
        // The answer and its buttons need the room the keyboard takes.
        isTyping = false
        Task {
            guard canUse() else { return }
            await model.ask(text, about: initialAbout, conversationID: scopedConversation)
        }
    }
}

/// Where Ask Totality's conversation scrolls to on open and while messages arrive.
enum AIScroll {
    static let bottom = "ai-bottom"

    /// Follows new messages when already pinned at the bottom or right after sending one yourself.
    static func follows(atBottom: Bool, newestIsOwn: Bool) -> Bool {
        atBottom || newestIsOwn
    }
}
