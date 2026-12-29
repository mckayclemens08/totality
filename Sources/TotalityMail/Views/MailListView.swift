import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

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

    @State private var discarding: MailDraft?
    @State private var refresher = Refresher()

    /// Drafts aren't messages, so they're listed on their own, above anything else in Drafts.
    private var drafts: [MailDraft] {
        guard model.place == .folder(.drafts) else { return [] }
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.mailbox.drafts }
        return model.mailbox.drafts.filter { draft in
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
        VStack(spacing: Space.s2) {
            MailSampleNote(model: model)
            MailAccountChips(model: model)
            if refresher.problem == Refresher.offlineLine && model.waiting == 0 {
                RefreshStatusLine(refresher)
            }
            if conversations.isEmpty, drafts.isEmpty, visibleArticles.isEmpty {
                // Still a scroll, so a pull checks for mail here too.
                GeometryReader { space in
                    ScrollView {
                        VStack(spacing: Space.s3) {
                            if notes.isVisible { notes }
                            if notes.failures.isEmpty && model.gmailRepairs.isEmpty && model.phase != .failed { empty }
                        }
                        .frame(minHeight: space.size.height, alignment: .top)
                    }
                    .pullsToRefresh(with: refresher)
                }
            } else {
                List {
                    if notes.isVisible {
                        notes
                            .listRowInsets(EdgeInsets(top: Space.s1, leading: 0, bottom: Space.s1, trailing: 0))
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
                    if model.place == .folder(.trash) {
                        Text("Mail here is permanently deleted after 30 days.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .bareListRow()
                    }
                    ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                        row(conversation)
                            .glassGroupRow(GlassGroupPosition(index: index, count: conversations.count))
                    }
                    if isSearching {
                        olderMail
                            .bareListRow()
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, Space.s6, for: .scrollContent)
                // The spinner stays until every account has been checked.
                .pullsToRefresh(with: refresher)
            }
        }
        .task(id: ObjectIdentifier(model)) {
            refresher.add("mail") { [model, onRefreshArticles] in
                await model.refresh()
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
                MailActionBar(model: model, conversations: model.selected, onDone: {})
            }
        }
        .confirmationDialog("Discard this draft?", isPresented: isDiscarding, titleVisibility: .visible, presenting: discarding) { draft in
            Button("Discard draft", role: .destructive) {
                Task { await model.discard(draft) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its words and files are deleted from this device and your others.")
        }
    }

    private var isDiscarding: Binding<Bool> {
        Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } })
    }

    private func draftRow(_ draft: MailDraft) -> some View {
        let theme = Theme.current
        return MailDraftRow(draft: draft)
            .tappable { onWrite(.resume(draft, in: model)) }
            .swipeActions(edge: .trailing) {
                Button("Discard", systemImage: "trash") { discarding = draft }
                    .tint(theme.danger.color)
            }
            .contextMenu {
                Button("Discard draft", systemImage: "trash", role: .destructive) { discarding = draft }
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
                systemImage: "tray", title: words.title, detail: words.detail,
                action: model.place == .inbox ? MailStateAction(label: "Compose") { onWrite(.new(in: model)) } : nil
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
                    HeaderPill("Search \(names) for older mail", systemImage: "clock.arrow.circlepath", expands: true) {
                        Task { await model.searchOutside() }
                    }
                    Text(OutsideWording.searchNote(names))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4)
        }
    }

    private func row(_ conversation: MailConversation) -> some View {
        let theme = Theme.current
        let isSelected = model.selection.contains(conversation.id)
        return MailRow(
            conversation: conversation, heading: conversation.heading(me: model.mailbox.address, showingRecipients: model.place.showsRecipients),
            date: MailDate.short(conversation.latest.date, now: model.today),
            purgeDate: model.place == .folder(.trash) ? conversation.latest.marks.trashedAt?.addingTimeInterval(30 * 86_400) : nil,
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
            Button("Select", systemImage: "checkmark.circle") { model.beginSelecting(conversation) }
            Divider()
            MailActionButtons(model: model, conversations: [conversation])
        }
    }

    private func run(_ action: MailAction, _ conversation: MailConversation) {
        Task { await model.perform(action, on: [conversation]) }
    }
}

/// One conversation on a list: who, when, what about, and the start of it. Unread mail carries a dot and
/// heavier type, so it reads without colour.
struct MailRow: View {
    let conversation: MailConversation
    let heading: String
    let date: String
    var purgeDate: Date? = nil
    let isSelecting: Bool
    let isSelected: Bool
    let isOpen: Bool

    static func badge(for sender: String, theme: Theme) -> (icon: String, tone: ColorToken) {
        let words = Set(sender.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["books", "library", "bookstore"]) { return ("book", theme.plum) }
        if !words.isDisjoint(with: ["ranger", "parks", "hiking"]) { return ("figure.hiking", theme.pine) }
        if !words.isDisjoint(with: ["dr", "clinic", "calendar"]) { return ("calendar", theme.gold) }
        if !words.isDisjoint(with: ["news", "newsletter", "crew"]) { return ("newspaper", theme.pine) }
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
        HStack(alignment: .top, spacing: Space.s3) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.headline)
                    .foregroundStyle(isSelected ? theme.accent.color : theme.textSecondary.color)
                    .frame(height: Space.s6 + Space.s2)
            }
            let badge = Self.badge(for: heading, theme: theme)
            TileIconSquare(conversation.isUnreadable ? "lock" : badge.icon, color: badge.tone.color)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text(heading)
                        .font(isUnread ? Typeface.tileRow.weight(.medium) : Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    if conversation.messages.count > 1 {
                        Text("\(conversation.messages.count)")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.horizontal, Space.s2)
                            .padding(.vertical, Space.s1 / 2)
                            .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                    }
                    Spacer(minLength: Space.s2)
                    Text(date)
                        .font(Typeface.tileDetail)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                if let purgeDate {
                    Text("Deletes \(purgeDate.formatted(date: .abbreviated, time: .omitted))")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.danger.color)
                }
                if conversation.isUnreadable {
                    Text("This message couldn’t be decrypted here.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text([conversation.subject, conversation.latest.preview].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(isUnread ? Typeface.caption.weight(.medium) : Typeface.caption)
                            .foregroundStyle(isUnread ? theme.textPrimary.color : theme.textSecondary.color)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if conversation.hasAttachments {
                            Image(systemName: "paperclip")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                                .accessibilityLabel("Has an attachment")
                        }
                        if conversation.isStarred {
                            Image(systemName: "star.fill")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.accent.color)
                                .accessibilityLabel("Starred")
                        }
                        if let outside = conversation.latest.outsideAccount {
                            // Which account it came through, small, on the subject's line.
                            Text(outside.provider.name)
                                .font(Typeface.micro)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, Space.s2)
                                .padding(.vertical, Space.s1 / 2)
                                .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                                .accessibilityLabel("In \(outside.provider.name), \(outside.address)")
                        }
                    }
                    if let problem {
                        Text(problem)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.danger.color)
                    }
                }
            }
            // Unread shows as a dot as well as heavier type, so it reads without colour.
            Circle()
                .fill(isUnread ? theme.textPrimary.color : .clear)
                .frame(width: Space.s2, height: Space.s2)
                .frame(maxHeight: .infinity)
        }
        .padding(.vertical, Space.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Rows share the list's glass card; the open or picked one gets a flat wash.
        .selectionWash(isOpen || isSelected, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous).inset(by: -Space.s2))
        .contentShape(RoundedRectangle(cornerRadius: Radius.md))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread ? "Unread" : "")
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
    @Environment(\.webAuthenticationSession) private var session
    let model: MailModel
    let refresher: Refresher
    var hasSaved = true

    private var showsOffline: Bool {
        model.isOffline && (model.waiting > 0 || (model.problemHasLasted && refresher.problem != Refresher.offlineLine))
    }

    var failures: [String] {
        var problems: [String] = []
        if model.checkFailed { problems.append(Self.serverFailure) }
        for problem in model.otherOutsideProblems where !problems.contains(problem) { problems.append(problem) }
        if let problem = refresher.problem, problem != Refresher.offlineLine,
           !problems.contains(problem) {
            problems.append(problem)
        }
        return problems
    }

    static let serverFailure = "Totality’s mail server isn’t answering"

    var isVisible: Bool {
        showsOffline || !model.gmailRepairs.isEmpty || !failures.isEmpty || model.mailbox.isFull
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
        VStack(spacing: Space.s2) {
            // A problem shows once it has lasted, or when changes are waiting.
            if showsOffline {
                StateBanner("You're offline", detail: offlineDetail)
                    .padding(.horizontal, Space.s4)
            }
            ForEach(model.gmailRepairs, id: \.id) { account in
                StateBanner("Sign in to Gmail again", systemImage: "exclamationmark.triangle",
                            detail: model.mailbox.outsideAccounts.count > 1 ? account.address : "Nothing is lost",
                            isProblem: true) {
                    HeaderPill(model.reconnecting == account.id ? "Signing in…" : "Sign in") {
                        let signIn = webSignIn(session)
                        Task { await model.reconnectGmail(account.id, signingIn: signIn) }
                    }
                    .disabled(model.reconnecting != nil || model.isDownloadingOutside)
                }
                .padding(.horizontal, Space.s4)
            }
            ForEach(failures, id: \.self) { problem in
                FailedRefreshCard(hasSaved: hasSaved, problem, refresher: refresher)
                    .padding(.horizontal, Space.s4)
            }
            if model.mailbox.isFull {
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
