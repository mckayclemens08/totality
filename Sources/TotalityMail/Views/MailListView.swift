import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

extension MailModel {
    var showsMailTools: Bool {
        guard showsInboxControls, phase == .ready else { return false }
        return place != .inbox || !mailbox.messages.isEmpty || !mailbox.outsideAccounts.isEmpty
            || !query.isEmpty || !inboxFilters.isEmpty || shownFilter != .all
    }
}

/// The conversations in the current place, and the bars that speak for the mailbox as a whole.
struct MailListView: View {
    let model: MailModel
    let opened: UUID?
    let onOpen: (MailConversation) -> Void
    let onWrite: (MailComposer) -> Void
    var articles: [ArticleInboxItem] = []
    var openArticle: ((UUID, String) -> Void)?
    var onRefreshArticles: (@MainActor @Sendable () async -> RefreshOutcome)?
    var unsubscribeArticle: ((String) async -> Void)?

    var onSearch: (() -> Void)?
    @Environment(\.isOffline) private var offline

    #if os(iOS)
    @State private var drag = MailSelectionDrag()
    #endif
    @State private var confirmingSearch = false
    @State private var permanentDelete: MailConversation?
    @State private var refresher = Refresher()
    @State private var atTop = true
    @State private var heldBanners: Banners?

    /// What may appear above and over the top of the mail. A change waits until the list is at its top.
    private struct Banners: Equatable {
        let offline: Bool
        let failed: Bool
        let notes: MailMailboxNotes.Shown
    }

    /// Drafts aren't messages, so they're listed on their own, above anything else in Drafts.
    private var drafts: [MailDraft] {
        guard model.place == .folder(.drafts) else { return [] }
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.shownDrafts }
        return model.shownDrafts.filter { draft in
            ([draft.subject, draft.body] + draft.recipients.flatMap { [$0.name, $0.address] } + draft.attachments.map(\.name))
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let theme = Theme.current
        let conversations = model.conversations
        let drafts = drafts
        let visibleArticles = model.place == .inbox && !model.isSelecting
            && model.inboxFilters.isEmpty && model.shownFilter == .all
            ? articles.filter { model.query.isEmpty || "\($0.title) \($0.handle) \($0.subtitle)".localizedCaseInsensitiveContains(model.query) }
            : []
        let notes = MailMailboxNotes(model: model, refresher: refresher, hasSaved: !conversations.isEmpty || !drafts.isEmpty || !visibleArticles.isEmpty)
        let now = Banners(
            offline: offline || model.isOffline || refresher.problem == Refresher.offlineLine,
            failed: model.checkFailed, notes: notes.shown)
        // The empty page has nothing being read, so it takes changes at once.
        let isEmpty = conversations.isEmpty && drafts.isEmpty && visibleArticles.isEmpty
        let banners = atTop || isEmpty ? now : heldBanners ?? now
        let heldNotes = notes.holding(banners.notes)
        VStack(spacing: Metric.tileGap) {
            MailSampleNote(model: model)
            if banners.offline {
                if banners.notes.offline == nil { OfflineLine() }
            } else if banners.failed {
                FailedRefreshCard(hasSaved: !model.mailbox.messages.isEmpty, refresher: refresher)
                    .padding(.horizontal, Space.s4)
            }
            if model.showsMailTools || (model.showsInboxControls && !visibleArticles.isEmpty) {
                if let onSearch {
                    SearchBoxButton("Search mail", action: onSearch)
                        .padding(.horizontal, Space.s4)
                }
                MailAccountChips(model: model)
            }
            if conversations.isEmpty, drafts.isEmpty, visibleArticles.isEmpty {
                // Still a scroll, so a pull checks for mail here too.
                GeometryReader { space in
                    ScrollView {
                        VStack(spacing: Space.s3) {
                            if notes.isVisible { notes }
                            if notes.failures.isEmpty && !notes.showsRepair && model.phase != .failed { empty }
                        }
                        .frame(minHeight: space.size.height, alignment: .top)
                    }
                    .pullsToRefresh(with: refresher)
                }
            } else {
                List {
                    if heldNotes.isVisible {
                        heldNotes
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: Metric.tileGap, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    // Subscribed articles, then drafts and conversations, each in one glass card, as on the canvas.
                    ForEach(Array(visibleArticles.enumerated()), id: \.element.id) { index, item in
                        Button {
                            openArticle?(item.id, item.title)
                        } label: {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Label(item.groupName.map { "\($0) · by @\(item.handle)" } ?? "Article · \(item.handle)@usetotality.com", systemImage: "doc.text")
                                    .labelStyle(.snug)
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                Text(item.title).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                                Text(item.subtitle.isEmpty ? item.excerpt : item.subtitle)
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassGroupRow(GlassGroupPosition(index: index, count: visibleArticles.count))
                        .swipeActions {
                            if let unsubscribeArticle {
                                Button("Unsubscribe") { Task { await unsubscribeArticle(item.handle) } }
                                    .tint(theme.accent.color)
                            }
                        }
                    }
                    ForEach(Array(drafts.enumerated()), id: \.element.id) { index, draft in
                        draftRow(draft)
                            .glassGroupRow(GlassGroupPosition(index: index, count: drafts.count))
                    }
                    ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                        row(conversation)
                            #if os(iOS)
                            .background(MailDragRow(id: conversation.id, model: model, drag: drag))
                            #endif
                            .overlay(alignment: .bottom) {
                                if index + 1 < conversations.count {
                                    theme.line.color.frame(height: Space.hairline)
                                        .padding(.horizontal, model.isSelecting ? 0 : -Space.s4)
                                        .offset(y: Space.s1 + Space.s1 / 2 - Space.hairline / 2)
                                        .allowsHitTesting(false)
                                }
                            }
                            .glassGroupRow(GlassGroupPosition(index: index, count: conversations.count))
                    }
                    if model.place == .folder(.trash), !model.isSelecting {
                        Text("Gone for good after 30 days.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity)
                            .padding(.top, Space.s2)
                            .bareListRow()
                    }
                    if isSearching, !model.isSelecting {
                        olderMail
                            .padding(.top, Space.s2)
                            .bareListRow()
                    }
                }
                #if os(iOS)
                .onDisappear { drag.detach() }
                .onAppear { drag.attachIfNeeded() }
                #endif
                .listStyle(.plain)
                .reportsAtTop($atTop)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, Space.s6, for: .scrollContent)
                // The spinner stays until every account has been checked.
                .pullsToRefresh(with: refresher)
            }
        }
        .onChange(of: now, initial: true) { _, new in if atTop || isEmpty { heldBanners = new } }
        .onChange(of: atTop) { _, top in if top { heldBanners = now } }
        // Another folder or account is the person's own move.
        .onChange(of: model.place) { atTop = true }
        .task(id: ObjectIdentifier(model)) {
            refresher.add("mail") { [model, onRefreshArticles] in
                await model.retryMailbox()
                let articlesOutcome = await onRefreshArticles?() ?? .done
                if model.isOffline || articlesOutcome == .offline { return .offline }
                if model.checkFailed || model.phase == .failed {
                    return .failed(MailMailboxNotes.serverFailure)
                }
                if let problem = model.otherOutsideProblems.first { return .failed(problem) }
                return articlesOutcome
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.isSelecting {
                MailActionBar(model: model, conversations: model.selected)
            }
        }
        .confirmsPermanentDelete($permanentDelete, title: { _ in "Delete this conversation permanently?" },
                                 detail: { OutsideWording.deletingForever($0.messages) }) { row in
            Task { await model.deleteTrashed([row]) }
        }
    }


    private func draftRow(_ draft: MailDraft) -> some View {
        let theme = Theme.current
        return MailDraftRow(draft: draft)
            .tappable { onWrite(.resume(draft, in: model)) }
            .swipeActions(edge: .trailing) {
                Button("Discard", systemImage: "trash") { model.discardWithUndo(draft) }
                    .tint(theme.danger.color)
            }
            .contextMenu {
                Button("Discard draft", systemImage: "trash", role: .destructive) { model.discardWithUndo(draft) }
            }
    }

    @ViewBuilder private var empty: some View {
        if case .loading = model.phase {
            SkeletonList(rows: 6)
                .padding(Space.s4)
        } else if !model.inboxFilters.isEmpty || (model.place == .inbox && model.shownFilter != .all) {
            MailStateView(systemImage: "line.3.horizontal.decrease.circle", title: "No mail matches",
                          detail: "Try another account or filter.",
                          action: MailStateAction(label: "Clear filters") {
                              model.inboxFilters = []
                              model.accountFilter = .all
                          })
            if isSearching { olderMail }
        } else if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let words = MailWording.empty(model.place)
            MailStateView(
                systemImage: model.place == .inbox ? "envelope" : "tray", title: words.title, detail: words.detail,
                action: model.place == .inbox ? MailStateAction(label: "Write one") { onWrite(.new(in: model)) } : nil
            )
        } else {
            VStack(spacing: Space.s4) {
                MailStateView(
                    systemImage: "magnifyingglass", title: "No mail matches",
                    detail: "Search covers the mail on this device, and nothing you type leaves it."
                )
                olderMail
            }
        }
    }

    private var isSearching: Bool {
        !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.mailbox.outsideAccounts.isEmpty
    }

    /// Outside accounts keep mail older than this device's 90 days. Looking there sends the words to
    /// the provider, so it only happens on a press, and says so.
    @ViewBuilder private var olderMail: some View {
        if isSearching {
            let theme = Theme.current
            let names = OutsideWording.names(model.mailbox.outsideAccounts.map(\.provider))
            let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let state = model.outsideSearch.flatMap { $0.query == query ? $0 : nil }
            VStack(alignment: .leading, spacing: Space.s2) {
                if state?.isSearching == true {
                    Label("Searching \(names)…", systemImage: "magnifyingglass")
                        .labelStyle(.snug)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                } else if let state {
                    Text(OutsideWording.searched(found: state.found, in: names))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    ForEach(state.problems, id: \.self) { problem in
                        MailStrip(systemImage: "exclamationmark.triangle", text: problem, isWarning: true)
                    }
                } else {
                    HeaderPill("Search older mail", expands: true) { confirmingSearch = true }
                        .confirmationDialog("Search \(names)?", isPresented: $confirmingSearch, titleVisibility: .visible) {
                            Button("Search older mail") { Task { await model.searchOutside() } }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(OutsideWording.searchNote(names))
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, model.conversations.isEmpty ? Space.s4 : 0)
        }
    }

    private func row(_ conversation: MailConversation) -> some View {
        let theme = Theme.current
        let isSelected = model.selection.contains(conversation.id)
        return MailRow(
            conversation: conversation, heading: conversation.heading(me: model.mailbox.address, showingRecipients: model.place.showsRecipients),
            date: MailRow.timestamp(conversation.latest.date, now: model.today),
            isSelecting: model.isSelecting, isSelected: isSelected, isOpen: opened == conversation.id
        )
        .tappable {
            if model.isSelecting { model.toggle(conversation) } else { onOpen(conversation) }
        }
        .swipeActions(edge: .leading) {
            if conversation.isUnread {
                Button("Read", systemImage: "envelope.open") { run(.markRead, conversation) }
                    .tint(theme.accent.color)
            } else {
                Button("Unread", systemImage: "envelope.badge") { run(.markUnread, conversation) }
                    .tint(theme.accent.color)
            }
            if conversation.isStarred {
                Button("Unstar", systemImage: "star.slash") { run(.unstar, conversation) }
                    .tint(theme.textSecondary.color)
            } else {
                Button("Star", systemImage: "star") { run(.star, conversation) }
                    .tint(theme.textSecondary.color)
            }
        }
        .swipeActions(edge: .trailing) {
            if model.place != .folder(.trash) {
                Button("Trash", systemImage: "trash", role: .destructive) { run(.trash, conversation) }
                    .tint(theme.danger.color)
            }
            if MailActions.canArchive(in: model.place) {
                Button("Archive", systemImage: "archivebox") { run(.archive, conversation) }
                    .tint(theme.textSecondary.color)
            }
            if MailActions.canMove(in: model.place) {
                Menu {
                    MailMoveButtons(model: model, conversations: [conversation])
                } label: {
                    Label("Move", systemImage: "folder")
                }
                .tint(theme.textTertiary.color)
            }
        }
        .contextMenu {
            if let account = conversation.latest.outsideAccount { Text(account.address) }
            if conversation.hasAttachments { Label("Has an attachment", systemImage: "paperclip") }
            Button("Select", systemImage: "checkmark.circle") { model.beginSelecting(conversation) }
            Divider()
            if model.place == .folder(.trash) {
                if let trashed = conversation.latest.marks.trashedAt {
                    Text("Deletes \(trashed.addingTimeInterval(30 * 86_400).formatted(date: .abbreviated, time: .omitted))")
                }
                MailActionButtons(model: model, conversations: [conversation]) { permanentDelete = conversation }
            } else {
                MailActionButtons(model: model, conversations: [conversation])
            }
        }
    }

    private func run(_ action: MailAction, _ conversation: MailConversation) {
        Task { await model.perform(action, on: [conversation]) }
    }
}

/// Unread mail uses heavier type and a spoken label.
struct MailRow: View {
    let conversation: MailConversation
    let heading: String
    let date: String
    @Environment(\.dynamicTypeSize) private var typeSize
    let isSelecting: Bool
    let isSelected: Bool
    let isOpen: Bool

    static func timestamp(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        // The phone's own clock: AM and PM, or 24 hours.
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return MailDate.short(date, now: now, calendar: calendar)
    }

    static func badge(for sender: String, theme: Theme) -> (icon: String, tone: ColorToken) {
        let words = Set(sender.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["books", "library", "bookstore"]) { return ("book", theme.plum) }
        if !words.isDisjoint(with: ["ranger", "parks", "hiking"]) { return ("figure.hiking", theme.pine) }
        if !words.isDisjoint(with: ["dr", "clinic", "calendar"]) { return ("calendar", theme.gold) }
        if !words.isDisjoint(with: ["news", "newsletter", "crew"]) { return ("newspaper", theme.pine) }
        if words.contains("rentals") { return ("house.fill", theme.clay) }
        if words.contains("dealfinder") { return ("envelope", theme.textTertiary) }
        return ("person.2", theme.blue)
    }

    private var problem: String? {
        switch conversation.problem {
        case .fine: nil
        case .notSent: "Not sent"
        case .bounced: "Couldn't be delivered"
        }
    }

    var body: some View {
        let theme = Theme.current
        let isUnread = conversation.isUnread
        let large = typeSize.isAccessibilitySize
        let layout = large && !isSelecting
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
            : AnyLayout(HStackLayout(spacing: Space.s3))
        layout {
            if isSelecting {
                TickMark(isDone: isSelected)
                Text(conversation.subject)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(large ? nil : 2)
            } else {
                let badge = Self.badge(for: heading, theme: theme)
                TileIconSquare(conversation.isUnreadable ? "lock" : badge.icon, color: badge.tone.color)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    HStack(spacing: Space.s1) {
                        Text(heading)
                            .font(Typeface.callout.weight(isUnread ? .bold : .medium))
                            .lineLimit(large ? nil : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        if conversation.messages.count > 1 {
                            Text("\(conversation.messages.count)").font(Typeface.micro)
                        }
                        if conversation.isStarred {
                            Image(systemName: "star.fill").font(Typeface.caption).accessibilityLabel("Starred")
                        }
                    }
                    .foregroundStyle(theme.textPrimary.color)
                    if conversation.isUnreadable {
                        Text("This message couldn’t be decrypted here.")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else {
                        let preview = conversation.latest.preview
                        if large {
                            Text(conversation.subject)
                                .font(Typeface.callout.weight(isUnread ? .semibold : .regular))
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            if !preview.isEmpty {
                                Text(preview).font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(2)
                            }
                        } else {
                            (Text(conversation.subject).foregroundColor(theme.textPrimary.color)
                         + Text(preview.isEmpty ? "" : " · " + preview)
                            .foregroundColor(isUnread ? theme.textPrimary.color : theme.textSecondary.color))
                            .font(Typeface.caption.weight(isUnread ? .semibold : .regular))
                            .lineLimit(1)
                        }
                        if let problem {
                            Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                        }
                    }
                }
                if !large { Spacer(minLength: 0) }
                Text(date)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading)
        .selectionWash(isOpen, in: RoundedRectangle(cornerRadius: Radius.md))
        .contentShape(RoundedRectangle(cornerRadius: Radius.md))
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text([isUnread ? "Unread" : nil, conversation.hasAttachments ? "Has an attachment" : nil,
                                  conversation.latest.outsideAccount?.address].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A draft waiting in Drafts. Tapping it picks the writing up where it was left.
struct MailDraftRow: View {
    let draft: MailDraft

    private var heading: String {
        let people = draft.to.map(\.displayName)
        return people.isEmpty ? "No recipients yet" : "To \(ListFormatter.localizedString(byJoining: people))"
    }

    private var preview: String {
        let words = draft.body.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != "-- " }
        return words.map(String.init) ?? "Nothing written yet"
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text("Draft")
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                Text(heading)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !draft.attachments.isEmpty {
                    Image(systemName: "paperclip")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityLabel("Has an attachment")
                }
            }
            Text(draft.subject.isEmpty ? "No subject" : draft.subject)
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
            Text(preview)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        }
        .padding(.vertical, Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Offline, a full mailbox: anything that's true of all the mail at once.
struct MailMailboxNotes: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.webAuthenticationSession) private var session
    let model: MailModel
    let refresher: Refresher
    var hasSaved = true

    /// What's drawn, as one value, so the list can keep it as it was while someone reads further down.
    struct Shown: Equatable {
        let offline: String?
        let repairs: [OutsideAccountLabel]
        let failures: [String]
        let isFull: Bool
    }

    var held: Shown?

    var shown: Shown {
        Shown(offline: showsOffline ? offlineDetail : nil, repairs: showsRepair ? model.gmailRepairs : [],
              failures: failures, isFull: model.mailbox.isFull)
    }

    func holding(_ shown: Shown) -> MailMailboxNotes {
        var copy = self
        copy.held = shown
        return copy
    }

    var showsOffline: Bool {
        model.isOffline && (model.waiting > 0 || (model.problemHasLasted && refresher.problem != Refresher.offlineLine))
    }

    var failures: [String] {
        var problems: [String] = []
        // The mailbox retry card already appears above search.
        for problem in model.otherOutsideProblems where !problems.contains(problem) { problems.append(problem) }
        if let problem = refresher.problem, problem != Refresher.offlineLine,
           !(model.checkFailed && problem == Self.serverFailure),
           !problems.contains(problem) {
            problems.append(problem)
        }
        return problems
    }

    static let serverFailure = "Totality’s mail server isn’t answering"

    var showsRepair: Bool { model.showsInboxControls && !model.gmailRepairs.isEmpty }

    var isVisible: Bool {
        let now = held ?? shown
        return now.offline != nil || !now.repairs.isEmpty || !now.failures.isEmpty || now.isFull
    }

    private var offlineDetail: String {
        switch model.waiting {
        case 0: "Your stored mail still opens."
        case 1: "One change will sync when you're back online."
        default: "\(model.waiting) changes will sync when you're back online."
        }
    }

    var body: some View {
        let theme = Theme.current
        let now = held ?? shown
        VStack(spacing: Space.s2) {
            // A problem shows once it has lasted, or when changes are waiting.
            if let detail = now.offline {
                StateBanner("You're offline", detail: detail)
                    .padding(.horizontal, Space.s4)
            }
            ForEach(now.repairs, id: \.id) { account in
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s3))
                    : AnyLayout(HStackLayout(spacing: Space.s3))
                layout {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.gold.color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.hairline * 2) {
                            Text("Sign in to Gmail again")
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                            Text(model.mailbox.outsideAccounts.count > 1 ? account.address : "Nothing is lost")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HeaderPill(model.reconnecting == account.id ? "Signing in…" : "Sign in") {
                        let signIn = webSignIn(session)
                        Task { await model.reconnectGmail(account.id, signingIn: signIn) }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(model.reconnecting != nil || model.isDownloadingOutside)
                }
                .itemCard()
                .padding(.horizontal, Space.s4)
            }
            ForEach(now.failures, id: \.self) { problem in
                FailedRefreshCard(hasSaved: hasSaved, problem, refresher: refresher)
                    .padding(.horizontal, Space.s4)
            }
            if now.isFull {
                Label("Your mailbox is full, so new mail is going back to its senders. Delete some mail to make room.", systemImage: "externaldrive.badge.exclamationmark")
                    .labelStyle(.snug)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s4)
            }
        }
    }
}

/// Says this isn't real mail, and shows each state the real thing can land in. It shows only on the
/// sample store, which only previews and tests use.
struct MailSampleNote: View {
    let model: MailModel

    @State private var scene = SampleMailStore.Scene.normal

    var body: some View {
        let theme = Theme.current
        if let sample = model.store as? SampleMailStore {
            HStack(spacing: Space.s2) {
                Text("Sample mail. Your real mailbox isn't connected yet.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                Menu("Try a state") {
                    Picker("State", selection: picked(sample)) {
                        ForEach(SampleMailStore.Scene.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                .font(Typeface.caption)
                .fixedSize()
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            .task { scene = await sample.scene }
        }
    }

    /// Reopens only on a pick. This view comes back after every reopen, and catching up with the store
    /// then mustn't count as one.
    private func picked(_ sample: SampleMailStore) -> Binding<SampleMailStore.Scene> {
        Binding {
            scene
        } set: { new in
            scene = new
            Task {
                await sample.use(new)
                await model.reopen()
            }
        }
    }
}
